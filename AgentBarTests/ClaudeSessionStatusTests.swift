import XCTest
@testable import AgentBar

/// Regression cover for "no Claude Code session is active but it still shows
/// Working".
///
/// Observed on 2026-08-11: two interactive `claude` CLI sessions were left open
/// at their prompts. Their processes stayed alive, so the liveness check in
/// `session(at:processIsRunning:)` never demoted them, and both sat in
/// **Working now** for 15 minutes still captioned "Session started".
///
/// The registry entry published `"status": "idle"` the entire time —
/// `ClaudeSessionRegistryEntry` simply did not decode the field.
final class ClaudeSessionStatusTests: XCTestCase {

    // MARK: - Decoding the registry entry

    /// Verbatim shape of `~/.claude/sessions/<pid>.json` for a 2.1.220 CLI
    /// session, captured from the machine that reproduced the bug.
    func testDecodesReportedStatusFromACLIEntry() throws {
        let json = """
        {"pid":31018,"sessionId":"43f7289a-5b4b-4528-bf32-98ce9cfdbe74",
         "cwd":"/Users/someone/Projects/AgentBar","startedAt":1786391252091,
         "procStart":"Mon Aug 10 19:47:30 2026","version":"2.1.220",
         "peerProtocol":1,"kind":"interactive","entrypoint":"cli",
         "name":"agentbar-62","nameSource":"derived","status":"idle",
         "updatedAt":1786391252142,"statusUpdatedAt":1786391252142}
        """
        let entry = try JSONDecoder().decode(
            ClaudeSessionRegistryEntry.self,
            from: Data(json.utf8)
        )
        XCTAssertEqual(entry.pid, 31018)
        XCTAssertEqual(entry.status, "idle")
        XCTAssertEqual(entry.reportedStatus, .idle)
    }

    /// Desktop entries publish no status at all. That must stay `unknown` — the
    /// desktop session in the same registry was genuinely working.
    func testDesktopEntryWithoutStatusIsUnknown() throws {
        let json = """
        {"pid":23308,"sessionId":"cb6e2d2b-ef23-4e73-ab0d-076cd4bda099",
         "cwd":"/Users/someone/Projects/AgentBar","startedAt":1786388475309,
         "version":"2.1.222","kind":"interactive","entrypoint":"claude-desktop"}
        """
        let entry = try JSONDecoder().decode(
            ClaudeSessionRegistryEntry.self,
            from: Data(json.utf8)
        )
        XCTAssertNil(entry.status)
        XCTAssertEqual(entry.reportedStatus, .unknown)
    }

    func testStatusParsingIsForgivingButConservative() {
        XCTAssertEqual(ClaudeSessionStatus(reported: "idle"), .idle)
        XCTAssertEqual(ClaudeSessionStatus(reported: "  IDLE  "), .idle)
        XCTAssertEqual(ClaudeSessionStatus(reported: "busy"), .unknown)
        XCTAssertEqual(ClaudeSessionStatus(reported: "running"), .unknown)
        XCTAssertEqual(ClaudeSessionStatus(reported: ""), .unknown)
        XCTAssertEqual(ClaudeSessionStatus(reported: nil), .unknown)
    }

    // MARK: - The demotion rule

    func testIdleStatusDemotesAnInferredWorkingSession() {
        XCTAssertEqual(
            ClaudeSessionStatusPolicy.resolvedState(inferred: .working, reported: .idle),
            .inactive
        )
        XCTAssertEqual(
            ClaudeSessionStatusPolicy.resolvedState(inferred: .autoApproving, reported: .idle),
            .inactive
        )
    }

    /// The safety property: an idle status must never be able to hide a card
    /// that needs the user, or repaint a failure as merely finished.
    func testIdleStatusNeverOverridesAttentionOrFailure() {
        let protected: [AgentState] = [
            .waitingPermission,
            .waitingInput,
            .failed,
            .usageLimited,
            .budgetLimited,
            .paused,
            .completed,
            .disconnected
        ]
        for state in protected {
            XCTAssertEqual(
                ClaudeSessionStatusPolicy.resolvedState(inferred: state, reported: .idle),
                state,
                "idle must not override \(state)"
            )
        }
    }

    /// A session with no published status keeps whatever AgentBar inferred, so
    /// the genuinely-working desktop session is untouched.
    func testUnknownStatusChangesNothing() {
        for state in AgentState.allCases {
            XCTAssertEqual(
                ClaudeSessionStatusPolicy.resolvedState(inferred: state, reported: .unknown),
                state
            )
        }
    }

    // MARK: - The stale caption

    /// "Session started" is a description of work in progress; it must not
    /// survive the demotion, which is what made the row look live.
    func testActivityIsClearedWhenTheStateIsDemoted() {
        XCTAssertNil(
            ClaudeSessionStatusPolicy.resolvedActivity(
                inferredState: .working,
                resolvedState: .inactive,
                activity: "Session started"
            )
        )
    }

    func testActivitySurvivesWhenTheStateIsUnchanged() {
        XCTAssertEqual(
            ClaudeSessionStatusPolicy.resolvedActivity(
                inferredState: .working,
                resolvedState: .working,
                activity: "Editing a file"
            ),
            "Editing a file"
        )
    }

    // MARK: - End to end

    /// The reported scenario: an idle CLI session must leave Working now.
    func testIdleCLISessionIsNotCountedAsWorking() {
        let inferred = AgentState.working
        let resolved = ClaudeSessionStatusPolicy.resolvedState(
            inferred: inferred,
            reported: .idle
        )
        XCTAssertFalse(resolved.isWorking, "an idle session must leave Working now")
        XCTAssertTrue(resolved.isFinished, "it belongs in Recently active instead")
        XCTAssertFalse(resolved.needsAttention, "and must not badge the menu bar")
    }
}
