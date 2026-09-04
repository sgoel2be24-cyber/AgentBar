import XCTest
import Darwin
@testable import AgentBar

final class CodexHookBridgeMapperTests: XCTestCase {
    private let observedAt = Date(timeIntervalSince1970: 1_786_300_000)

    func testPermissionMappingKeepsExactModelAndExcludesTranscriptContent() throws {
        let input = try decodeHook(
            #"{"session_id":"session-1","transcript_path":"/secret/transcript.jsonl","cwd":"/Users/shikhar/dev/AgentBar","hook_event_name":"PermissionRequest","model":"gpt-5.6-sol","permission_mode":"default","turn_id":"turn-1","tool_name":"Bash","tool_use_id":"tool-1","tool_input":{"command":"git status","description":"Inspect repository status","prompt":"SECRET PROMPT"}}"#
        )

        let mapping = CodexHookEventMapper.map(input, observedAt: observedAt)

        XCTAssertEqual(mapping.permissionRequestID, RequestID("tool-1"))
        XCTAssertEqual(mapping.events.count, 2)
        guard case .sessionObserved(let session) = mapping.events[0].payload else {
            return XCTFail("Expected session observation")
        }
        XCTAssertEqual(session.harness, .codexRuntime)
        XCTAssertEqual(session.model?.identifier, "gpt-5.6-sol")
        XCTAssertEqual(session.model?.provenance, .hookEvent)
        XCTAssertEqual(session.state, .waitingPermission)
        XCTAssertFalse(session.currentActivity?.contains("SECRET") == true)

        guard case .permissionRequested(let request) = mapping.events[1].payload else {
            return XCTFail("Expected permission request")
        }
        XCTAssertEqual(request.kind, .command)
        XCTAssertNil(request.commandPreview)
        XCTAssertEqual(request.summary, "Codex requested permission to use Bash.")
        XCTAssertFalse(request.summary.contains("git"))
        XCTAssertFalse(request.summary.contains("SECRET"))
        XCTAssertNil(request.providerRisk)
        XCTAssertEqual(request.interactionMode, .unknown)
    }

    func testSubagentLifecycleUsesAgentIDAndParentSession() throws {
        let input = try decodeHook(
            #"{"session_id":"parent","cwd":"/tmp/project","hook_event_name":"SubagentStart","model":"gpt-5.6-sol","permission_mode":"default","turn_id":"turn","agent_id":"child","agent_type":"reviewer"}"#
        )

        let mapping = CodexHookEventMapper.map(input, observedAt: observedAt)
        guard case .sessionObserved(let session) = mapping.events[0].payload else {
            return XCTFail("Expected session observation")
        }
        XCTAssertEqual(session.id, SessionID("child"))
        XCTAssertEqual(session.parentID, SessionID("parent"))
        XCTAssertEqual(session.displayName, "reviewer")
        XCTAssertEqual(session.state, .working)
    }

    func testPermissionResponseUsesDocumentedAllowAndDenyShapes() throws {
        let allow = try decodeJSON(XCTUnwrap(CodexHookResponse.permission(.allowOnce)))
        let deny = try decodeJSON(XCTUnwrap(CodexHookResponse.permission(.deny)))

        XCTAssertEqual(value(at: ["hookSpecificOutput", "decision", "behavior"], in: allow), "allow")
        XCTAssertEqual(value(at: ["hookSpecificOutput", "decision", "behavior"], in: deny), "deny")
        XCTAssertEqual(value(at: ["hookSpecificOutput", "decision", "message"], in: deny), "Denied in AgentBar.")
        XCTAssertNil(CodexHookResponse.permission(.abstain))
    }

    func testPermissionMappingUsesCommandOnlyForBroadScopeAndDoesNotRetainIt() throws {
        let input = try decodeHook(
            #"{"session_id":"session-1","cwd":"/tmp/project","hook_event_name":"PermissionRequest","model":"gpt-5.6-sol","tool_name":"Bash","tool_use_id":"tool-2","tool_input":{"command":"sudo rm -rf /tmp/cache","prompt":"SECRET"}}"#
        )

        let mapping = CodexHookEventMapper.map(input, observedAt: observedAt)
        guard case .permissionRequested(let request) = mapping.events[1].payload else {
            return XCTFail("Expected permission request")
        }
        XCTAssertTrue(request.requiresSecondConfirmation)
        XCTAssertNil(request.commandPreview)
        XCTAssertFalse(request.summary.contains("sudo"))
        XCTAssertFalse(request.summary.contains("SECRET"))
    }

    private func decodeHook(_ json: String) throws -> CodexHookInput {
        try JSONDecoder().decode(CodexHookInput.self, from: Data(json.utf8))
    }

    private func decodeJSON(_ json: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
    }

    private func value(at keys: [String], in root: [String: Any]) -> String? {
        var current: Any = root
        for key in keys {
            guard let object = current as? [String: Any], let next = object[key] else { return nil }
            current = next
        }
        return current as? String
    }
}

@MainActor
final class CodexHookBridgeControllerTests: XCTestCase {
    func testUserDecisionReturnsToSynchronousPermissionHook() async throws {
        let coordinator = AgentBarStateCoordinator()
        let controller = CodexHookBridgeController(
            coordinator: coordinator,
            pollNanoseconds: 1_000_000
        )
        let input = try JSONDecoder().decode(
            CodexHookInput.self,
            from: Data(
                #"{"session_id":"session-1","cwd":"/tmp/project","hook_event_name":"PermissionRequest","model":"gpt-5.6-sol","permission_mode":"default","turn_id":"turn-1","tool_name":"Bash","tool_use_id":"tool-1","tool_input":{"command":"git status"}}"#.utf8
            )
        )

        let responseTask = Task { await controller.handle(input) }
        for _ in 0..<100 where coordinator.permissionStore.pending.isEmpty {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(coordinator.permissionStore.pending.map(\.id), [RequestID("tool-1")])

        coordinator.permissionStore.decide(RequestID("tool-1"), .allowOnce)
        let response = await responseTask.value

        XCTAssertTrue(response?.contains(#""behavior":"allow""#) == true)
        XCTAssertTrue(coordinator.permissionStore.pending.isEmpty)
        XCTAssertTrue(coordinator.permissionStore.awaitingProvider.isEmpty)
        XCTAssertEqual(coordinator.permissionStore.resolved.first?.status, .applied)
    }
}

final class CodexHookBridgeServerTests: XCTestCase {
    func testOwnerOnlySocketRoundTripsOneBoundedRequest() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketURL = directory.appendingPathComponent("codex.sock")
        let server = CodexHookBridgeServer(socketPath: socketURL.path) { _ in
            CodexHookResponse.permission(.deny)
        }
        server.start()
        defer { server.stop() }

        let attributes = try FileManager.default.attributesOfItem(atPath: socketURL.path)
        XCTAssertEqual(attributes[.posixPermissions] as? NSNumber, NSNumber(value: 0o600))

        let fd = try connectUnixSocket(path: socketURL.path)
        defer { close(fd) }
        let request = #"{"session_id":"s","cwd":"/tmp","hook_event_name":"PermissionRequest","tool_use_id":"t"}"# + "\n"
        _ = request.withCString { Darwin.write(fd, $0, strlen($0)) }

        var buffer = [UInt8](repeating: 0, count: 2_048)
        let count = Darwin.read(fd, &buffer, buffer.count)
        XCTAssertGreaterThan(count, 0)
        let response = String(decoding: buffer[..<max(count, 0)], as: UTF8.self)
        XCTAssertTrue(response.contains(#""behavior":"deny""#))
    }

    func testBundledLauncherForwardsRawHookAndPrintsOnlyDecision() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketURL = directory.appendingPathComponent("codex.sock")
        let server = CodexHookBridgeServer(socketPath: socketURL.path) { input in
            CodexHookResponse.permission(input.model == "gpt-5.6-sol" ? .allowOnce : .deny)
        }
        server.start()
        defer { server.stop() }

        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let launcher = sourceRoot.appendingPathComponent("scripts/agentbar-codex-bridge")
        let process = Process()
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [launcher.path]
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = Pipe()
        var environment = ProcessInfo.processInfo.environment
        environment["AGENTBAR_CODEX_HOOK_SOCKET"] = socketURL.path
        environment["AGENTBAR_CODEX_HOOK_TIMEOUT"] = "3"
        process.environment = environment

        try process.run()
        let payload = #"{"session_id":"s","cwd":"/tmp","hook_event_name":"PermissionRequest","model":"gpt-5.6-sol","tool_use_id":"t"}"#
        try inputPipe.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try inputPipe.fileHandleForWriting.close()
        process.waitUntilExit()
        let output = try outputPipe.fileHandleForReading.readToEnd() ?? Data()
        let response = String(decoding: output, as: UTF8.self)

        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(response.contains(#""behavior":"allow""#))
        XCTAssertFalse(response.contains("session_id"))
    }

    private func connectUnixSocket(path: String) throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.ECONNREFUSED) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: bytes.count) { destination in
                for (index, byte) in bytes.enumerated() { destination[index] = byte }
            }
        }
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard result == 0 else {
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED)
        }
        return fd
    }
}
