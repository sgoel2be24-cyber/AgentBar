import XCTest
import Foundation
import Darwin
@testable import AgentBar

final class ClaudeHookBridgeTests: XCTestCase {
    func testSessionStartMapsExactClaudeModelWithoutReadingTranscript() throws {
        let input = try decode("""
        {
          "session_id": "claude-session-1",
          "transcript_path": "/private/conversation.jsonl",
          "cwd": "/tmp/project",
          "hook_event_name": "SessionStart",
          "permission_mode": "default",
          "source": "startup",
          "model": "claude-opus-5"
        }
        """)
        let observedAt = Date(timeIntervalSince1970: 1_800_000_000)

        let mapping = ClaudeHookEventMapper.map(input, observedAt: observedAt)
        let session = try session(from: mapping.events)

        XCTAssertEqual(session.provider, .claude)
        XCTAssertEqual(session.harness, .claudeCode)
        XCTAssertEqual(session.model?.identifier, "claude-opus-5")
        XCTAssertEqual(session.model?.provenance, .hookEvent)
        // Opening a session is not work; it is registered and tracked, but the
        // card only enters Working now once a turn actually starts. See
        // `SessionStartIsNotWorkingTests`.
        XCTAssertEqual(session.state, .inactive)
        XCTAssertEqual(session.startedAt, observedAt)
        XCTAssertNil(mapping.permissionRequestID)
    }

    func testPermissionRequestUsesKnownSessionModelAndMapsCommand() throws {
        let input = try decode("""
        {
          "session_id": "claude-session-1",
          "cwd": "/tmp/project",
          "hook_event_name": "PermissionRequest",
          "permission_mode": "default",
          "tool_name": "Bash",
          "tool_use_id": "tool-42",
          "tool_input": {
            "command": "npm test",
            "description": "Run the test suite"
          }
        }
        """)
        let observedAt = Date(timeIntervalSince1970: 1_800_000_100)
        let knownModel = ModelIdentity(
            identifier: "claude-opus-5",
            displayName: "claude-opus-5",
            provenance: .hookEvent,
            observedAt: observedAt.addingTimeInterval(-100)
        )

        let mapping = ClaudeHookEventMapper.map(
            input,
            observedAt: observedAt,
            knownModel: knownModel
        )
        let session = try session(from: mapping.events)
        let request = try permission(from: mapping.events)

        XCTAssertEqual(session.state, .waitingPermission)
        XCTAssertEqual(session.model, knownModel)
        XCTAssertEqual(request.id, RequestID("tool-42"))
        XCTAssertEqual(request.provider, .claude)
        XCTAssertEqual(request.harness, .claudeCode)
        XCTAssertEqual(request.kind, .command)
        XCTAssertEqual(request.summary, "Claude Code requested permission to use Bash.")
        XCTAssertNil(request.commandPreview)
        XCTAssertEqual(request.model, knownModel)
        XCTAssertEqual(mapping.permissionRequestID, RequestID("tool-42"))
    }

    func testSubagentMapsParentAndExactType() throws {
        let input = try decode("""
        {
          "session_id": "parent-session",
          "cwd": "/tmp/project",
          "hook_event_name": "SubagentStart",
          "agent_id": "agent-abc",
          "agent_type": "Explore"
        }
        """)

        let session = try session(
            from: ClaudeHookEventMapper.map(input, observedAt: Date()).events
        )

        XCTAssertEqual(session.id, SessionID("agent-abc"))
        XCTAssertEqual(session.parentID, SessionID("parent-session"))
        XCTAssertEqual(session.displayName, "Explore")
        XCTAssertTrue(session.isSubagent)
    }

    func testPermissionResponsesMatchClaudeHookContract() throws {
        let allow = try responseObject(ClaudeHookResponse.permission(.allowOnce))
        let deny = try responseObject(ClaudeHookResponse.permission(.deny))

        XCTAssertEqual(decision(in: allow)?["behavior"] as? String, "allow")
        XCTAssertEqual(decision(in: deny)?["behavior"] as? String, "deny")
        XCTAssertEqual(decision(in: deny)?["message"] as? String, "Denied in AgentBar.")
        XCTAssertNil(ClaudeHookResponse.permission(.abstain))
    }

    func testServerRoundTripReturnsPermissionDecision() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketURL = directory.appendingPathComponent("claude.sock")
        let handled = expectation(description: "handled")
        let server = ClaudeHookBridgeServer(socketPath: socketURL.path) { input in
            XCTAssertEqual(input.hookEventName, "PermissionRequest")
            handled.fulfill()
            return ClaudeHookResponse.permission(.allowOnce)
        }
        server.start()
        defer { server.stop() }

        let response = try send(
            """
            {"session_id":"s1","cwd":"/tmp","hook_event_name":"PermissionRequest","tool_name":"Bash","tool_use_id":"t1","tool_input":{"command":"true"}}
            """,
            to: socketURL.path
        )

        wait(for: [handled], timeout: 1)
        XCTAssertEqual(decision(in: try responseObject(response))?["behavior"] as? String, "allow")
        XCTAssertEqual(permissions(at: socketURL), 0o600)
    }

    private func decode(_ json: String) throws -> ClaudeHookInput {
        try JSONDecoder().decode(ClaudeHookInput.self, from: Data(json.utf8))
    }

    private func session(from events: [AgentEvent]) throws -> AgentSession {
        for event in events {
            if case .sessionObserved(let session) = event.payload { return session }
        }
        throw CocoaError(.coderInvalidValue)
    }

    private func permission(from events: [AgentEvent]) throws -> PermissionRequest {
        for event in events {
            if case .permissionRequested(let request) = event.payload { return request }
        }
        throw CocoaError(.coderInvalidValue)
    }

    private func responseObject(_ text: String?) throws -> [String: Any] {
        let text = try XCTUnwrap(text)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        )
    }

    private func decision(in root: [String: Any]) -> [String: Any]? {
        let output = root["hookSpecificOutput"] as? [String: Any]
        return output?["decision"] as? [String: Any]
    }

    private func send(_ json: String, to socketPath: String) throws -> String {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { close(fd) }

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = socketPath.utf8CString
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: bytes.count) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = byte }
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(result, 0)

        let payload = Data((json + "\n").utf8)
        _ = payload.withUnsafeBytes { raw in
            Darwin.write(fd, raw.baseAddress, raw.count)
        }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &buffer, buffer.count)
        XCTAssertGreaterThan(count, 0)
        return String(decoding: buffer[..<max(count, 0)], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func permissions(at url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}

@MainActor
final class ClaudeHookBridgeControllerTests: XCTestCase {
    func testReturnedDecisionLeavesNoAwaitingProviderCard() async throws {
        let coordinator = AgentBarStateCoordinator()
        let controller = ClaudeHookBridgeController(
            coordinator: coordinator,
            pollNanoseconds: 1_000_000
        )
        let input = try JSONDecoder().decode(
            ClaudeHookInput.self,
            from: Data(
                #"{"session_id":"claude-session-1","cwd":"/tmp/project","hook_event_name":"PermissionRequest","permission_mode":"default","tool_name":"Bash","tool_use_id":"tool-42","tool_input":{"command":"true"}}"#.utf8
            )
        )

        let responseTask = Task { await controller.handle(input) }
        for _ in 0..<100 where coordinator.permissionStore.pending.isEmpty {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(coordinator.permissionStore.pending.map(\.id), [RequestID("tool-42")])

        coordinator.permissionStore.decide(RequestID("tool-42"), .deny)
        let response = await responseTask.value

        XCTAssertTrue(response?.contains(#""behavior":"deny""#) == true)
        XCTAssertTrue(coordinator.permissionStore.pending.isEmpty)
        XCTAssertTrue(coordinator.permissionStore.awaitingProvider.isEmpty)
        XCTAssertEqual(coordinator.permissionStore.resolved.first?.status, .denied)
    }
}

final class ClaudeHookInstallerTests: XCTestCase {
    private var tempDir: URL!
    private var settingsURL: URL!
    private var sourceURL: URL!
    private var targetURL: URL!

    override func setUp() {
        super.setUp()
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        settingsURL = tempDir.appendingPathComponent(".claude/settings.json")
        sourceURL = tempDir.appendingPathComponent("bundled-bridge")
        targetURL = tempDir.appendingPathComponent(".agentbar/bin/agentbar-claude-bridge")
        try! Data("claude-bridge-v1".utf8).write(to: sourceURL)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: tempDir)
        super.tearDown()
    }

    func testInstallPreservesExistingSettingsAndAddsSevenEvents() throws {
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let original: [String: Any] = [
            "model": "opus",
            "theme": "dark",
            "enabledPlugins": ["example": true],
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "/existing/hook"]]]]
            ]
        ]
        try JSONSerialization.data(withJSONObject: original).write(to: settingsURL)

        let result = try makeInstaller().install(now: Date(timeIntervalSince1970: 1_700_000_000))
        let root = try decodedSettings()
        let hooks = try XCTUnwrap(root["hooks"] as? [String: Any])
        let stopGroups = try XCTUnwrap(hooks["Stop"] as? [[String: Any]])

        XCTAssertEqual(root["model"] as? String, "opus")
        XCTAssertEqual(root["theme"] as? String, "dark")
        XCTAssertNotNil(root["enabledPlugins"])
        XCTAssertEqual(Set(hooks.keys), ClaudeHookReadinessAuditor.requiredEvents)
        XCTAssertEqual(stopGroups.count, 2)
        XCTAssertNotNil(result.backupRoot)
        XCTAssertEqual(permissions(at: settingsURL), 0o600)
        XCTAssertEqual(permissions(at: targetURL), 0o700)
    }

    func testFreshInstallCreatesOnlySettingsAndBridge() throws {
        let result = try makeInstaller().install()

        XCTAssertEqual(Set(result.changedPaths), Set([settingsURL, targetURL]))
        XCTAssertNil(result.backupRoot)
        XCTAssertEqual(try Data(contentsOf: targetURL), Data("claude-bridge-v1".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: tempDir.appendingPathComponent(".claude/hooks/config.json").path)
        )
    }

    func testSecondInstallIsIdempotent() throws {
        _ = try makeInstaller().install()
        let settingsBefore = try Data(contentsOf: settingsURL)
        let bridgeBefore = try Data(contentsOf: targetURL)

        let result = try makeInstaller().install()

        XCTAssertTrue(result.changedPaths.isEmpty)
        XCTAssertNil(result.backupRoot)
        XCTAssertEqual(try Data(contentsOf: settingsURL), settingsBefore)
        XCTAssertEqual(try Data(contentsOf: targetURL), bridgeBefore)
    }

    func testMalformedSettingsBlocksBeforeWritingBridge() throws {
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("not-json".utf8).write(to: settingsURL)

        XCTAssertThrowsError(try makeInstaller().install())
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetURL.path))
        XCTAssertEqual(try Data(contentsOf: settingsURL), Data("not-json".utf8))
    }

    func testReadinessReportsDisabledWithoutChangingUserSetting() throws {
        try FileManager.default.createDirectory(
            at: settingsURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(#"{"disableAllHooks":true}"#.utf8).write(to: settingsURL)
        let auditor = ClaudeHookReadinessAuditor(
            homeDirectory: tempDir,
            settingsURL: settingsURL,
            bridgeCommand: targetURL.path
        )

        let report = auditor.audit()

        XCTAssertTrue(report.hooksDisabled)
        XCTAssertEqual(report.statusLabel, "Hooks disabled")
        XCTAssertEqual(try Data(contentsOf: settingsURL), Data(#"{"disableAllHooks":true}"#.utf8))
    }

    private func makeInstaller() -> ClaudeHookInstaller {
        ClaudeHookInstaller(
            homeDirectory: tempDir,
            settingsURL: settingsURL,
            bridgeSourceURL: sourceURL,
            bridgeTargetURL: targetURL
        )
    }

    private func decodedSettings() throws -> [String: Any] {
        try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any]
        )
    }

    private func permissions(at url: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }
}
