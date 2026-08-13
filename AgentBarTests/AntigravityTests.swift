import XCTest
@testable import AgentBar

/// Antigravity stores each conversation as SQLite at
/// `~/.gemini/antigravity/conversations/<uuid>.db`. Verified against a real
/// conversation on 2026-08-14: a single exchange produced four rows in `steps`,
/// all with `status = 3`, and the conversation text lives in blob columns
/// (`step_payload`, `metadata`, `render_info`, …) plus a full transcript under
/// `brain/<uuid>/.system_generated/logs/`.
final class AntigravityTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let conversationID = "20f46332-7c01-41ce-bc6b-f1939ef9c5a3"

    private func conversation(
        steps: Int = 4,
        status: Int? = 3,
        updatedAt: Date? = nil
    ) -> AntigravityConversation {
        AntigravityConversation(
            id: conversationID,
            stepCount: steps,
            latestStatus: status,
            updatedAt: updatedAt ?? now
        )
    }

    // MARK: - Working detection

    /// Growth in trajectory steps is the signal, exactly as bubble rows are for
    /// Cursor: neither editor exposes a usable "is generating" flag on disk.
    func testStepGrowthMarksTheConversationWorking() {
        XCTAssertEqual(
            AntigravitySessionMapper.state(conversation: conversation(), isStreaming: true),
            .working
        )
    }

    /// The observed end state of a real run: four steps, all `status = 3`.
    func testFinishedRunIsCompleted() {
        XCTAssertEqual(
            AntigravitySessionMapper.state(
                conversation: conversation(steps: 4, status: 3),
                isStreaming: false
            ),
            .completed
        )
    }

    /// An unrecognised status is not evidence of anything. No live run has been
    /// sampled, so any value other than the observed finished one falls to
    /// inactive rather than being guessed into `working`.
    func testUnknownStatusIsNotTreatedAsWorking() {
        for status in [0, 1, 2, 7, nil] {
            let state = AntigravitySessionMapper.state(
                conversation: conversation(status: status),
                isStreaming: false
            )
            XCTAssertFalse(state.isWorking, "status \(String(describing: status))")
            XCTAssertEqual(state, .inactive)
        }
    }

    /// A conversation created but never run is not worth a row.
    func testConversationWithNoStepsIsNotListed() {
        XCTAssertNil(
            AntigravitySessionMapper.session(
                conversation: conversation(steps: 0, status: nil),
                isStreaming: false,
                lastActivityAt: nil,
                observedAt: now
            )
        )
    }

    // MARK: - Session identity

    func testSessionCarriesAntigravityIdentity() throws {
        let session = try XCTUnwrap(
            AntigravitySessionMapper.session(
                conversation: conversation(),
                isStreaming: true,
                lastActivityAt: now,
                observedAt: now
            )
        )
        XCTAssertEqual(session.provider, .antigravity)
        XCTAssertEqual(session.harness, .antigravityIDE)
        XCTAssertEqual(session.source.integration, .antigravityLocalSession)
        XCTAssertEqual(session.state, .working)
        XCTAssertEqual(session.id, SessionID("antigravity:\(conversationID)"))
    }

    /// Antigravity records no model in the conversation database, so the card
    /// says so rather than assuming a Gemini version from the account plan.
    func testNoModelIsClaimedWhenNoneIsRecorded() throws {
        let session = try XCTUnwrap(
            AntigravitySessionMapper.session(
                conversation: conversation(),
                isStreaming: false,
                lastActivityAt: nil,
                observedAt: now
            )
        )
        XCTAssertNil(session.model)
        XCTAssertEqual(session.harnessModelLabel, "Antigravity · Model unavailable")
    }

    /// The row label comes from the conversation UUID. Antigravity's own titles
    /// are derived from the user's first message, so they are prompt content
    /// and must never be read.
    func testDisplayNameUsesTheUUIDRatherThanAnyTitle() {
        XCTAssertEqual(
            AntigravitySessionMapper.displayName(for: conversation()),
            "Antigravity 20f46332"
        )
    }

    /// Same monotonicity rule that the Cursor regression established: the
    /// reducer drops observations older than the one it holds, so the timestamp
    /// must never fall back when a run ends.
    func testTimestampNeverGoesBackwardsWhenTheRunEnds() throws {
        let fileTime = now.addingTimeInterval(-600)
        let lastGrowth = now

        let streaming = try XCTUnwrap(
            AntigravitySessionMapper.session(
                conversation: conversation(updatedAt: fileTime),
                isStreaming: true,
                lastActivityAt: lastGrowth,
                observedAt: now
            )
        )
        let stopped = try XCTUnwrap(
            AntigravitySessionMapper.session(
                conversation: conversation(updatedAt: fileTime),
                isStreaming: false,
                lastActivityAt: lastGrowth,
                observedAt: now.addingTimeInterval(30)
            )
        )
        XCTAssertEqual(streaming.updatedAt, lastGrowth)
        XCTAssertGreaterThanOrEqual(stopped.updatedAt, streaming.updatedAt)
    }

    // MARK: - Privacy boundary

    /// The `steps` table keeps the conversation itself in blob columns, and a
    /// full transcript sits beside the database. The reader must name neither.
    func testQuerySurfaceExcludesEveryContentColumn() {
        XCTAssertTrue(
            AntigravityConversationReader.allowedColumns
                .isDisjoint(with: AntigravityConversationReader.forbiddenColumns),
            "a content column entered the Antigravity query surface"
        )
        XCTAssertEqual(AntigravityConversationReader.allowedColumns, ["idx", "status"])
    }

    func testForbiddenColumnsCoverTheObservedContentFields() {
        for column in ["step_payload", "metadata", "render_info", "task_details", "permissions"] {
            XCTAssertTrue(
                AntigravityConversationReader.forbiddenColumns.contains(column),
                "\(column) must be listed as content"
            )
        }
    }

    func testMappedSessionCarriesNoConversationContent() throws {
        let session = try XCTUnwrap(
            AntigravitySessionMapper.session(
                conversation: conversation(),
                isStreaming: true,
                lastActivityAt: now,
                observedAt: now
            )
        )
        XCTAssertNil(session.currentActivity)
        XCTAssertNil(session.projectName)
        XCTAssertNil(session.workingDirectory)
    }

    // MARK: - Reader degradation

    func testMissingInstallReadsAsEmpty() {
        let reader = AntigravityConversationReader(
            conversationsDirectory: URL(fileURLWithPath: "/nonexistent/antigravity")
        )
        XCTAssertFalse(reader.isAvailable)
        XCTAssertTrue(reader.read().isEmpty)
    }

    func testCorruptDatabaseIsSkippedRatherThanCrashing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ag-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("not sqlite".utf8).write(to: dir.appendingPathComponent("bad.db"))

        let reader = AntigravityConversationReader(conversationsDirectory: dir)
        XCTAssertTrue(reader.isAvailable)
        XCTAssertTrue(reader.read().isEmpty)
    }

    /// Exercises the real store when Antigravity is installed, so a schema
    /// change surfaces here rather than as a silently empty section.
    func testReadsTheLiveStoreWhenPresent() throws {
        let reader = AntigravityConversationReader()
        try XCTSkipUnless(
            reader.isAvailable,
            "Antigravity is not installed at \(reader.conversationsDirectory.path)"
        )
        let conversations = reader.read()
        try XCTSkipIf(conversations.isEmpty, "Antigravity has no conversations yet")

        for conversation in conversations {
            XCTAssertFalse(conversation.id.isEmpty)
            XCTAssertGreaterThanOrEqual(conversation.stepCount, 0)
        }
    }
}
