import XCTest
@testable import AgentBar

final class DesktopAgentActivityObserverTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_786_301_400)

    func testCodexTranscriptMapsExactModelEffortAndCurrentToolWithoutContent() throws {
        var accumulator = CodexTranscriptAccumulator()
        for line in [
            #"{"timestamp":"2026-08-09T18:48:20Z","type":"session_meta","payload":{"session_id":"codex-1","timestamp":"2026-08-09T18:48:20Z","cwd":"/tmp/AgentBar","originator":"Codex Desktop","base_instructions":"PRIVATE"}}"#,
            #"{"timestamp":"2026-08-09T18:48:21Z","type":"turn_context","payload":{"turn_id":"turn-1","cwd":"/tmp/AgentBar","model":"gpt-5.6-sol","effort":"high","user_message":"PRIVATE"}}"#,
            #"{"timestamp":"2026-08-09T18:48:22Z","type":"response_item","payload":{"type":"function_call","name":"apply_patch","arguments":"PRIVATE"}}"#
        ] {
            let record = try JSONDecoder().decode(CodexTranscriptRecord.self, from: Data(line.utf8))
            XCTAssertFalse(String(reflecting: record).contains("PRIVATE"))
            accumulator.consume(record)
        }

        let session = try XCTUnwrap(accumulator.session(at: now))
        XCTAssertEqual(session.id, SessionID("codex-1"))
        XCTAssertEqual(session.harness, .codexDesktop)
        XCTAssertEqual(session.model?.identifier, "gpt-5.6-sol")
        XCTAssertEqual(session.model?.reasoningEffortOrVariant, "high")
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.currentActivity, "Editing files")
        XCTAssertEqual(session.projectName, "AgentBar")
    }

    func testCodexTaskCompleteMovesSessionOutOfActiveWork() throws {
        var accumulator = CodexTranscriptAccumulator()
        for line in [
            #"{"timestamp":"2026-08-09T18:48:20Z","type":"session_meta","payload":{"session_id":"codex-1","cwd":"/tmp/AgentBar","originator":"Codex Desktop"}}"#,
            #"{"timestamp":"2026-08-09T18:48:21Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-08-09T18:48:25Z","type":"event_msg","payload":{"type":"task_complete"}}"#
        ] {
            accumulator.consume(try JSONDecoder().decode(CodexTranscriptRecord.self, from: Data(line.utf8)))
        }

        let session = try XCTUnwrap(accumulator.session(at: now))
        XCTAssertEqual(session.state, .completed)
        XCTAssertNil(session.currentActivity)
    }

    func testCodexDesktopEscalationBecomesAttentionWithoutRetainingToolInput() throws {
        var accumulator = CodexTranscriptAccumulator()
        for line in [
            #"{"timestamp":"2026-08-09T18:48:20Z","type":"session_meta","payload":{"session_id":"codex-approval","cwd":"/tmp/AgentBar","originator":"Codex Desktop"}}"#,
            #"{"timestamp":"2026-08-09T18:48:21Z","type":"turn_context","payload":{"model":"gpt-5.6-sol","effort":"high"}}"#,
            #"{"timestamp":"2026-08-09T18:48:22Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","input":"const secret = 'PRIVATE COMMAND'; const options = {\"sandbox_permissions\":\"require_escalated\"};"}}"#
        ] {
            let record = try JSONDecoder().decode(CodexTranscriptRecord.self, from: Data(line.utf8))
            XCTAssertFalse(String(reflecting: record).contains("PRIVATE COMMAND"))
            accumulator.consume(record)
        }

        let session = try XCTUnwrap(accumulator.session(at: now))
        XCTAssertEqual(session.state, .waitingPermission)
        XCTAssertEqual(session.currentActivity, "Approval needed in Codex")
        XCTAssertEqual(session.model?.identifier, "gpt-5.6-sol")
    }

    func testCodexDesktopToolResultClearsApprovalAttention() throws {
        var accumulator = CodexTranscriptAccumulator()
        for line in [
            #"{"timestamp":"2026-08-09T18:48:20Z","type":"session_meta","payload":{"session_id":"codex-approval","cwd":"/tmp/AgentBar","originator":"Codex Desktop"}}"#,
            #"{"timestamp":"2026-08-09T18:48:22Z","type":"response_item","payload":{"type":"custom_tool_call","name":"exec","input":"{\"sandbox_permissions\":\"require_escalated\"}"}}"#,
            #"{"timestamp":"2026-08-09T18:48:24Z","type":"response_item","payload":{"type":"custom_tool_call_output"}}"#
        ] {
            accumulator.consume(try JSONDecoder().decode(CodexTranscriptRecord.self, from: Data(line.utf8)))
        }

        let session = try XCTUnwrap(accumulator.session(at: now))
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.currentActivity, "Reviewing tool results")
    }

    func testClaudeTranscriptTracksModelToolAndCompletionWithoutText() throws {
        var accumulator = ClaudeTranscriptAccumulator()
        let records = [
            #"{"type":"user","timestamp":"2026-08-09T18:48:23Z","sessionId":"claude-1","cwd":"/tmp/AgentBar","message":{"role":"user","content":"PRIVATE PROMPT"}}"#,
            #"{"type":"assistant","timestamp":"2026-08-09T18:48:24Z","sessionId":"claude-1","cwd":"/tmp/AgentBar","message":{"role":"assistant","model":"claude-sonnet-5","content":[{"type":"tool_use","name":"Bash","input":{"command":"PRIVATE COMMAND"}}]}}"#
        ]
        for line in records {
            let record = try JSONDecoder().decode(ClaudeTranscriptRecord.self, from: Data(line.utf8))
            XCTAssertFalse(String(reflecting: record).contains("PRIVATE"))
            accumulator.consume(record)
        }

        var session = try XCTUnwrap(accumulator.session(at: now, processIsRunning: true))
        XCTAssertEqual(session.model?.identifier, "claude-sonnet-5")
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.currentActivity, "Running a command")

        let completion = #"{"type":"assistant","timestamp":"2026-08-09T18:48:25Z","sessionId":"claude-1","cwd":"/tmp/AgentBar","message":{"role":"assistant","model":"claude-sonnet-5","stop_reason":"end_turn","content":[{"type":"text","text":"PRIVATE RESPONSE"}]}}"#
        let completionRecord = try JSONDecoder().decode(
            ClaudeTranscriptRecord.self,
            from: Data(completion.utf8)
        )
        accumulator.consume(completionRecord)
        session = try XCTUnwrap(accumulator.session(at: now, processIsRunning: true))
        XCTAssertEqual(session.state, .completed)
        XCTAssertNil(session.currentActivity)
    }

    func testClaudeProcessParserReadsExactDesktopModelAndEffort() {
        let output = """
          100 /Applications/Claude.app/Contents/Helpers/disclaimer /path/claude --output-format stream-json --effort low --model claude-sonnet-5
          101 /path/claude --output-format stream-json --model=claude-opus-5 --effort=xhigh
          102 /Applications/Claude.app/Contents/MacOS/Claude
        """

        let parsed = ClaudeProcessMetadataParser.parse(output)

        XCTAssertEqual(parsed[100]?.model, "claude-sonnet-5")
        XCTAssertEqual(parsed[100]?.effort, "low")
        XCTAssertEqual(parsed[101]?.model, "claude-opus-5")
        XCTAssertEqual(parsed[101]?.effort, "xhigh")
        XCTAssertNil(parsed[102])
    }

    func testProcessOutputReaderDrainsOutputLargerThanPipeBuffer() {
        let output = ProcessOutputReader.read(
            executableURL: URL(fileURLWithPath: "/usr/bin/jot"),
            arguments: ["20000"]
        )

        XCTAssertTrue(output.hasPrefix("1\n2\n"))
        XCTAssertTrue(output.contains("20000"))
    }

    func testClaudeWorkingSessionWithoutLiveProcessBecomesDisconnected() throws {
        var accumulator = ClaudeTranscriptAccumulator()
        let line = #"{"type":"user","timestamp":"2026-08-09T18:48:23Z","sessionId":"claude-1","cwd":"/tmp/AgentBar","message":{"role":"user","content":"hello"}}"#
        accumulator.consume(try JSONDecoder().decode(ClaudeTranscriptRecord.self, from: Data(line.utf8)))

        let session = try XCTUnwrap(accumulator.session(at: now, processIsRunning: false))
        XCTAssertEqual(session.state, .disconnected)
    }

    func testScannerPublishesWorkingModelAndCompletionAcrossIncrementalWrites() async throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentBarScannerTests-\(UUID().uuidString)")
        let sessions = home.appendingPathComponent(".codex/sessions/2026/08/10")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: home) }

        let journal = sessions.appendingPathComponent("rollout-test.jsonl")
        let initial = [
            #"{"timestamp":"2026-08-09T19:17:51.006Z","type":"session_meta","payload":{"session_id":"short-turn","cwd":"/tmp/AgentBar","originator":"Codex Desktop"}}"#,
            #"{"timestamp":"2026-08-09T19:17:51.006Z","type":"event_msg","payload":{"type":"task_started"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(initial.utf8).write(to: journal)

        let scanner = DesktopAgentActivityScanner(homeDirectory: home, processList: { "" })
        let initialObservation = await observedSession(in: scanner, id: "short-turn")
        var session = try XCTUnwrap(initialObservation)
        XCTAssertEqual(session.state, .working)
        XCTAssertNil(session.model)

        try append(
            #"{"timestamp":"2026-08-09T19:17:51.769Z","type":"turn_context","payload":{"cwd":"/tmp/AgentBar","model":"gpt-5.6-luna","effort":"medium"}}"# + "\n",
            to: journal
        )
        let modelObservation = await observedSession(in: scanner, id: "short-turn")
        session = try XCTUnwrap(modelObservation)
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.model?.identifier, "gpt-5.6-luna")
        XCTAssertEqual(session.model?.reasoningEffortOrVariant, "medium")

        try append(
            #"{"timestamp":"2026-08-09T19:17:53.478Z","type":"event_msg","payload":{"type":"task_complete"}}"# + "\n",
            to: journal
        )
        let completionObservation = await observedSession(in: scanner, id: "short-turn")
        session = try XCTUnwrap(completionObservation)
        XCTAssertEqual(session.state, .completed)
        XCTAssertEqual(session.model?.identifier, "gpt-5.6-luna")
    }

    private func observedSession(
        in scanner: DesktopAgentActivityScanner,
        id: String
    ) async -> AgentSession? {
        let scanDate = DateUtils.parseISO8601("2026-08-09T19:17:55Z") ?? Date()
        return await scanner.scan(at: scanDate).compactMap { event -> AgentSession? in
            guard case .sessionObserved(let session) = event.payload,
                  session.id == SessionID(id) else { return nil }
            return session
        }.first
    }

    private func append(_ string: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(string.utf8))
    }
}
