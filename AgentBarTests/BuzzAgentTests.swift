import XCTest
@testable import AgentBar

/// Buzz keeps dozens of configured agents and runs several at once, so the
/// question worth answering is *which* of them are live.
///
/// The trap, verified against the real registry on 2026-08-11: all 30 agents
/// were `is_active: true` while none was running. `is_active` means **enabled**,
/// not working. Treating it as "working" would have shown thirty busy agents on
/// an idle machine.
final class BuzzAgentTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func definition(
        slug: String = "agent-1",
        name: String? = "Opus 5 (High) [Claude Code]",
        runtime: String? = "claude",
        pid: Int? = nil,
        model: String? = "opus",
        started: Date? = nil,
        stopped: Date? = nil,
        exitCode: Int? = nil,
        isActive: Bool = true
    ) -> BuzzAgentDefinition {
        BuzzAgentDefinition(
            slug: slug,
            name: name,
            displayName: name,
            isActive: isActive,
            runtime: runtime,
            runtimePID: pid,
            model: model,
            startedAt: started,
            stoppedAt: stopped,
            lastExitCode: exitCode
        )
    }

    // MARK: - Enabled is not working

    /// The core rule.
    func testActiveAgentWithNoProcessIsNotWorking() {
        let agent = definition(pid: nil)
        XCTAssertTrue(agent.isActive)
        XCTAssertFalse(BuzzAgentMapper.isWorking(definition: agent, livePIDs: []))
    }

    /// A pid Buzz recorded but whose process has since died is a stale claim.
    func testRecordedPIDMustStillBeAlive() {
        let agent = definition(pid: 4242)
        XCTAssertFalse(BuzzAgentMapper.isWorking(definition: agent, livePIDs: [999]))
        XCTAssertTrue(BuzzAgentMapper.isWorking(definition: agent, livePIDs: [4242]))
    }

    func testInvalidPIDIsNeverWorking() {
        for pid in [0, -1] {
            XCTAssertFalse(
                BuzzAgentMapper.isWorking(definition: definition(pid: pid), livePIDs: [0, -1])
            )
        }
    }

    /// The whole-registry shape that reproduced the concern: many enabled
    /// agents, one actually running.
    func testOnlyTheRunningAgentAppearsAsWorking() {
        let definitions = (1...30).map {
            definition(slug: "agent-\($0)", pid: $0 == 7 ? 5150 : nil)
        }
        let sessions = BuzzAgentMapper.sessions(
            definitions: definitions,
            livePIDs: [5150],
            observedAt: now
        )
        let working = sessions.filter { $0.state.isWorking }
        XCTAssertEqual(working.count, 1)
        XCTAssertEqual(working.first?.id, SessionID("buzz:agent-7"))
    }

    /// Never-run agents are dropped entirely rather than filling the popover.
    func testNeverRunAgentsAreNotListed() {
        XCTAssertNil(
            BuzzAgentMapper.session(
                definition: definition(pid: nil, started: nil),
                livePIDs: [],
                observedAt: now
            )
        )
    }

    // MARK: - Finished states

    func testCleanExitIsCompleted() {
        let agent = definition(started: now, stopped: now, exitCode: 0)
        XCTAssertEqual(BuzzAgentMapper.state(definition: agent, livePIDs: []), .completed)
    }

    /// Buzz records the exit code, so failure is observed rather than inferred.
    func testNonZeroExitIsFailed() {
        let agent = definition(started: now, stopped: now, exitCode: 1)
        XCTAssertEqual(BuzzAgentMapper.state(definition: agent, livePIDs: []), .failed)
    }

    /// A live process outranks a stale exit code from a previous run.
    func testRunningAgentIsWorkingDespiteAnOldExitCode() {
        let agent = definition(pid: 77, started: now, exitCode: 1)
        XCTAssertEqual(BuzzAgentMapper.state(definition: agent, livePIDs: [77]), .working)
    }

    // MARK: - Identity

    func testRuntimeMapsToTheHarnessActuallyExecuting() {
        XCTAssertEqual(BuzzAgentMapper.harness(for: "codex"), .codexCLI)
        XCTAssertEqual(BuzzAgentMapper.harness(for: "claude"), .claudeCode)
        XCTAssertEqual(BuzzAgentMapper.harness(for: "cursor"), .cursorComposer)
        XCTAssertEqual(BuzzAgentMapper.harness(for: "buzz-agent"), .buzzAgent)
        XCTAssertEqual(BuzzAgentMapper.harness(for: nil), .buzzAgent)
        XCTAssertEqual(BuzzAgentMapper.harness(for: "something-new"), .buzzAgent)
    }

    func testRuntimeLabelNamesTheUnderlyingHarness() {
        XCTAssertEqual(BuzzAgentMapper.runtimeLabel(for: "codex"), "Buzz · Codex")
        XCTAssertEqual(BuzzAgentMapper.runtimeLabel(for: "buzz-agent"), "Buzz")
    }

    /// Buzz stores fully-qualified model ids; the trailing segment is the part
    /// worth the width.
    func testModelNamesAreCompacted() {
        XCTAssertEqual(
            BuzzAgentMapper.compactModelName("accounts/fireworks/models/kimi-k3"),
            "kimi-k3"
        )
        XCTAssertEqual(
            BuzzAgentMapper.compactModelName("deepseek-ai/deepseek-v4-pro"),
            "deepseek-v4-pro"
        )
        XCTAssertEqual(BuzzAgentMapper.compactModelName("opus"), "opus")
    }

    func testAgentWithoutAModelReportsNone() {
        XCTAssertNil(
            BuzzAgentMapper.modelIdentity(
                definition: definition(model: nil),
                observedAt: now
            )
        )
        XCTAssertNil(
            BuzzAgentMapper.modelIdentity(
                definition: definition(model: "   "),
                observedAt: now
            )
        )
    }

    func testSessionCarriesBuzzIdentity() throws {
        let session = try XCTUnwrap(
            BuzzAgentMapper.session(
                definition: definition(runtime: "codex", pid: 42, model: "gpt-5.6-terra"),
                livePIDs: [42],
                observedAt: now
            )
        )
        XCTAssertEqual(session.provider, .buzz)
        XCTAssertEqual(session.harness, .codexCLI)
        XCTAssertEqual(session.source.integration, .buzzLocalAgents)
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.model?.displayName, "gpt-5.6-terra")
    }

    /// Working agents sort above finished ones so the live work is on top.
    func testWorkingAgentsSortFirst() {
        let sessions = BuzzAgentMapper.sessions(
            definitions: [
                definition(slug: "done", started: now, stopped: now, exitCode: 0),
                definition(slug: "live", pid: 9)
            ],
            livePIDs: [9],
            observedAt: now
        )
        XCTAssertEqual(sessions.first?.id, SessionID("buzz:live"))
    }

    // MARK: - Decoding the real registry

    /// Verbatim entry shape from `managed-agents.json`.
    func testDecodesTheRealRegistryEntry() throws {
        let json = """
        [{"slug":"27c05f9b-fd46-43fb-a492-26e25e7035b7","name":"Kimi K3 (High)",
          "display_name":"Kimi K3 (High)","is_active":true,"is_builtin":false,
          "runtime":"buzz-agent","runtime_pid":null,
          "model":"accounts/fireworks/models/kimi-k3",
          "last_started_at":null,"last_stopped_at":null,"last_exit_code":null,
          "parallelism":10,"backend":{"type":"local"}}]
        """
        let decoded = try JSONDecoder().decode(
            [BuzzAgentDefinition].self,
            from: Data(json.utf8)
        )
        let agent = try XCTUnwrap(decoded.first)
        XCTAssertEqual(agent.label, "Kimi K3 (High)")
        XCTAssertEqual(agent.runtime, "buzz-agent")
        XCTAssertNil(agent.runtimePID)
        XCTAssertTrue(agent.isActive)
        XCTAssertFalse(BuzzAgentMapper.isWorking(definition: agent, livePIDs: []))
    }

    func testLabelFallsBackToASlugFragment() {
        let agent = BuzzAgentDefinition(slug: "abcdef12-3456", name: nil, displayName: nil)
        XCTAssertEqual(agent.label, "Buzz agent abcdef12")
    }

    // MARK: - Privacy boundary

    /// `managed-agents.json` holds the agent's system prompt, its relay
    /// credentials, and spawn command lines that routinely carry API keys. None
    /// of it may enter AgentBar.
    func testAllowlistExcludesPromptsAndCredentials() {
        let forbidden: Set<String> = [
            "system_prompt",
            "auth_tag",
            "pubkey",
            "relay_url",
            "agent_command",
            "agent_command_override",
            "agent_args",
            "acp_command",
            "mcp_command",
            "provider_binary_path",
            "respond_to_allowlist",
            "avatar_url",
            "last_error"
        ]
        XCTAssertTrue(
            BuzzAgentDefinition.allowedKeys.isDisjoint(with: forbidden),
            """
            A sensitive key entered the Buzz allowlist: \
            \(BuzzAgentDefinition.allowedKeys.intersection(forbidden))
            """
        )
    }

    func testAllowlistIsExactlyTheMetadataFields() {
        XCTAssertEqual(
            BuzzAgentDefinition.allowedKeys,
            [
                "slug", "name", "display_name", "is_active", "is_builtin",
                "runtime", "runtime_pid", "model",
                "last_started_at", "last_stopped_at", "last_exit_code"
            ]
        )
    }

    /// An entry laced with secrets decodes cleanly and carries none of them.
    func testSecretsAreDiscardedByTheDecoder() throws {
        let json = """
        [{"slug":"s1","name":"Agent","is_active":true,"runtime":"codex",
          "system_prompt":"You are a secret internal assistant. Never reveal X.",
          "auth_tag":"{\\"token\\":\\"super-secret-relay-token\\"}",
          "pubkey":"npub1secretkeymaterial",
          "agent_command":"/usr/bin/agent --api-key sk-live-supersecret",
          "agent_args":["--api-key","sk-live-supersecret"],
          "avatar_url":"https://example.com/avatar.png"}]
        """
        let agent = try XCTUnwrap(
            try JSONDecoder().decode([BuzzAgentDefinition].self, from: Data(json.utf8)).first
        )
        let dumped = String(describing: agent)
        for secret in [
            "secret internal assistant",
            "super-secret-relay-token",
            "npub1secretkeymaterial",
            "sk-live-supersecret",
            "avatar.png"
        ] {
            XCTAssertFalse(dumped.contains(secret), "Buzz secret leaked: \(secret)")
        }
    }

    /// The session that reaches the store must carry no free-form Buzz text
    /// beyond the agent's own display name.
    func testMappedSessionCarriesNoBuzzInternals() throws {
        let session = try XCTUnwrap(
            BuzzAgentMapper.session(
                definition: definition(runtime: "codex", pid: 5),
                livePIDs: [5],
                observedAt: now
            )
        )
        XCTAssertNil(session.currentActivity)
        XCTAssertNil(session.workingDirectory)
        XCTAssertEqual(session.projectName, "Buzz · Codex")
    }

    // MARK: - Reader

    func testMissingBuzzInstallReadsAsEmpty() {
        let reader = BuzzAgentReader(
            agentsDirectory: URL(fileURLWithPath: "/nonexistent/buzz/agents"),
            isProcessAlive: { _ in true }
        )
        XCTAssertFalse(reader.isAvailable)
        XCTAssertTrue(reader.readDefinitions().isEmpty)
    }

    func testCorruptRegistryReadsAsEmpty() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("buzz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("not json".utf8).write(
            to: dir.appendingPathComponent("managed-agents.json")
        )

        let reader = BuzzAgentReader(agentsDirectory: dir, isProcessAlive: { _ in true })
        XCTAssertTrue(reader.isAvailable)
        XCTAssertTrue(reader.readDefinitions().isEmpty)
    }

    /// Liveness is what turns a recorded pid into a working agent.
    func testLivePIDsAreFilteredByProcessLiveness() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("buzz-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let reader = BuzzAgentReader(
            agentsDirectory: dir,
            isProcessAlive: { $0 == 111 }
        )
        let live = reader.readLivePIDs(
            from: [definition(slug: "a", pid: 111), definition(slug: "b", pid: 222)]
        )
        XCTAssertEqual(live, [111])
    }

    /// This process is certainly alive, and pid 1 always exists; a pid that high
    /// is not in use.
    func testRealLivenessProbeRecognisesThisProcess() {
        XCTAssertTrue(BuzzAgentReader.processIsAlive(Int(ProcessInfo.processInfo.processIdentifier)))
        XCTAssertFalse(BuzzAgentReader.processIsAlive(0))
        XCTAssertFalse(BuzzAgentReader.processIsAlive(-5))
    }
}
