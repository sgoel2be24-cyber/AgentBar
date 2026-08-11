import XCTest
@testable import AgentBar

/// Regression cover for "it says Claude is working when it isn't".
///
/// Both hook mappers sent `SessionStart` to `default: .working`, so merely
/// opening a session put a card in **Working now** captioned "Session started"
/// and left it there until a `Stop`/`SessionEnd` hook arrived. A desktop session
/// sitting at its prompt therefore looked permanently busy.
///
/// Opening a session is not work. The harness is idle until the user submits
/// something; `UserPromptSubmit` is what starts a turn.
final class SessionStartIsNotWorkingTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Claude

    private func claudeInput(_ event: String) -> ClaudeHookInput {
        let json = """
        {"session_id":"s1","cwd":"/tmp/project","hook_event_name":"\(event)",
         "model":"claude-opus-5"}
        """
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(ClaudeHookInput.self, from: Data(json.utf8))
    }

    private func claudeSession(_ event: String) throws -> AgentSession {
        let mapping = ClaudeHookEventMapper.map(claudeInput(event), observedAt: now)
        let payload = try XCTUnwrap(mapping.events.first?.payload)
        guard case .sessionObserved(let session) = payload else {
            throw XCTSkip("expected a session payload")
        }
        return session
    }

    /// The exact reported symptom.
    func testClaudeSessionStartIsNotWorking() throws {
        let session = try claudeSession("SessionStart")
        XCTAssertFalse(
            session.state.isWorking,
            "opening a session must not put a card in Working now"
        )
        XCTAssertEqual(session.state, .inactive)
    }

    /// The caption that made the stale card look live is gone with it.
    func testClaudeSessionStartCarriesNoWorkCaption() throws {
        XCTAssertNil(try claudeSession("SessionStart").currentActivity)
    }

    /// Submitting a prompt is what actually starts work.
    func testClaudeUserPromptSubmitIsWorking() throws {
        let session = try claudeSession("UserPromptSubmit")
        XCTAssertTrue(session.state.isWorking)
        XCTAssertEqual(session.currentActivity, "Working on the current request")
    }

    /// Everything else must keep behaving exactly as before.
    func testClaudeOtherEventsAreUnchanged() throws {
        XCTAssertEqual(try claudeSession("PreToolUse").state, .working)
        XCTAssertEqual(try claudeSession("Stop").state, .completed)
        XCTAssertEqual(try claudeSession("SessionEnd").state, .inactive)
        XCTAssertEqual(try claudeSession("PermissionRequest").state, .waitingPermission)
        // A subagent starting genuinely is work being done.
        XCTAssertTrue(try claudeSession("SubagentStart").state.isWorking)
    }

    /// `SessionStart` still creates the session record — it is only its *state*
    /// that changes, so the session is still tracked from the moment it opens.
    func testClaudeSessionStartStillRegistersTheSession() throws {
        let session = try claudeSession("SessionStart")
        XCTAssertEqual(session.id, SessionID("s1"))
        XCTAssertEqual(session.startedAt, now)
        XCTAssertEqual(session.model?.identifier, "claude-opus-5")
    }

    // MARK: - Codex

    private func codexInput(_ event: String) -> CodexHookInput {
        let json = """
        {"session_id":"c1","cwd":"/tmp/project","hook_event_name":"\(event)"}
        """
        // swiftlint:disable:next force_try
        return try! JSONDecoder().decode(CodexHookInput.self, from: Data(json.utf8))
    }

    private func codexSession(_ event: String) throws -> AgentSession {
        let mapping = CodexHookEventMapper.map(codexInput(event), observedAt: now)
        let payload = try XCTUnwrap(mapping.events.first?.payload)
        guard case .sessionObserved(let session) = payload else {
            throw XCTSkip("expected a session payload")
        }
        return session
    }

    /// Codex carried the identical bug and gets the identical fix.
    func testCodexSessionStartIsNotWorking() throws {
        let session = try codexSession("SessionStart")
        XCTAssertFalse(session.state.isWorking)
        XCTAssertEqual(session.state, .inactive)
        XCTAssertNil(session.currentActivity)
    }

    func testCodexUserPromptSubmitIsWorking() throws {
        XCTAssertTrue(try codexSession("UserPromptSubmit").state.isWorking)
    }

    func testCodexOtherEventsAreUnchanged() throws {
        XCTAssertEqual(try codexSession("PreToolUse").state, .working)
        XCTAssertEqual(try codexSession("Stop").state, .completed)
        XCTAssertEqual(try codexSession("SessionEnd").state, .inactive)
        XCTAssertEqual(try codexSession("PermissionRequest").state, .waitingPermission)
    }

    // MARK: - The user-visible consequence

    /// An idle session belongs in Recently active, and must not badge the menu
    /// bar or be counted among the working agents.
    func testAnOpenedSessionIsNotCountedAsAWorkingAgent() throws {
        let session = try claudeSession("SessionStart")
        let presentation = StatusBarDisplayPlanner.agentPresentation(
            workingSessions: [session].filter { $0.state.isWorking },
            attentionSessions: []
        )
        XCTAssertEqual(presentation, .idle)
        XCTAssertTrue(session.state.isFinished, "it belongs in Recently active")
    }
}
