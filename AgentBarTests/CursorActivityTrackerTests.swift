import XCTest
@testable import AgentBar

/// Regression cover for "Cursor is working but AgentBar doesn't show it".
///
/// The original implementation keyed `working` off
/// `composerData.generatingBubbleIds`. Sampling a live agent run on 2026-08-11
/// showed that field is **empty on disk even mid-stream** — all twenty
/// composers reported zero while one was visibly streaming — so the working
/// state could never fire.
///
/// What did move was the `bubbleId:<composerId>:…` row count. The capture, at
/// four-second intervals:
///
/// ```
/// 16:33:53  a0dbebf4  bubbles=463  gen=0   ← agent starts
/// 16:33:57  a0dbebf4  bubbles=468  gen=0
/// 16:34:01  a0dbebf4  bubbles=473  gen=0
/// 16:34:05  a0dbebf4  bubbles=476  gen=0
/// …
/// 16:35:51  a0dbebf4  bubbles=489  gen=0   ← agent done
/// 16:36:07  a0dbebf4  bubbles=489  gen=0   ← flat
/// ```
final class CursorActivityTrackerTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let composer = "a0dbebf4-954b-4818-b67d-13d508e9076d"

    // MARK: - The captured run

    /// Replays the real capture: growth means working, and the flat tail after
    /// the turn ends must stop reporting it.
    func testReplayOfTheLiveCaptureTracksTheRun() {
        var tracker = CursorActivityTracker()

        // First sighting establishes a baseline and claims nothing.
        XCTAssertTrue(
            tracker.update(counts: [composer: 463], at: start).isEmpty,
            "a first sighting is not evidence of growth"
        )

        // Growth across the run.
        for (offset, count) in [(4.0, 468), (8.0, 473), (12.0, 476)] {
            let working = tracker.update(
                counts: [composer: count],
                at: start.addingTimeInterval(offset)
            )
            XCTAssertTrue(working.contains(composer), "should be working at +\(offset)s")
        }

        // The turn ends at 489 and the count stops moving. Inside the grace the
        // card is held; beyond it, the composer is no longer working.
        let done = start.addingTimeInterval(120)
        XCTAssertTrue(tracker.update(counts: [composer: 489], at: done).contains(composer))

        let afterGrace = done.addingTimeInterval(CursorActivityTracker.activityGrace + 1)
        XCTAssertTrue(
            tracker.update(counts: [composer: 489], at: afterGrace).isEmpty,
            "a flat row count must stop reporting the composer as working"
        )
    }

    // MARK: - Rules

    func testFirstObservationNeverReportsWorking() {
        var tracker = CursorActivityTracker()
        XCTAssertTrue(tracker.update(counts: [composer: 100], at: start).isEmpty)
    }

    func testUnchangedCountIsNotWorking() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: [composer: 100], at: start)
        XCTAssertTrue(
            tracker.update(
                counts: [composer: 100],
                at: start.addingTimeInterval(4)
            ).isEmpty
        )
    }

    /// Cursor can prune old rows; a shrinking count is not activity.
    func testShrinkingCountIsNotWorking() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: [composer: 100], at: start)
        XCTAssertTrue(
            tracker.update(
                counts: [composer: 90],
                at: start.addingTimeInterval(4)
            ).isEmpty
        )
    }

    /// Rows do not arrive on a metronome — a tool call pauses them — so a short
    /// grace stops the card flickering mid-turn.
    func testGraceHoldsTheStateThroughAPauseInRows() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: [composer: 100], at: start)
        _ = tracker.update(counts: [composer: 105], at: start.addingTimeInterval(4))

        let midGrace = start.addingTimeInterval(4 + CursorActivityTracker.activityGrace - 1)
        XCTAssertTrue(tracker.update(counts: [composer: 105], at: midGrace).contains(composer))
    }

    func testStateExpiresOnceTheGracePasses() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: [composer: 100], at: start)
        _ = tracker.update(counts: [composer: 105], at: start.addingTimeInterval(4))

        let expired = start.addingTimeInterval(4 + CursorActivityTracker.activityGrace + 1)
        XCTAssertTrue(tracker.update(counts: [composer: 105], at: expired).isEmpty)
    }

    /// Cursor runs several agents at once; each composer is tracked separately.
    func testComposersAreTrackedIndependently() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: ["a": 10, "b": 20], at: start)

        let working = tracker.update(
            counts: ["a": 15, "b": 20],
            at: start.addingTimeInterval(4)
        )
        XCTAssertEqual(working, ["a"])
    }

    func testBothComposersCanWorkAtOnce() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: ["a": 10, "b": 20], at: start)
        let working = tracker.update(
            counts: ["a": 15, "b": 25],
            at: start.addingTimeInterval(4)
        )
        XCTAssertEqual(working, ["a", "b"])
    }

    /// A composer that disappears from the store must not linger as working.
    func testDeletedComposerIsForgotten() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: [composer: 10], at: start)
        _ = tracker.update(counts: [composer: 15], at: start.addingTimeInterval(4))
        XCTAssertTrue(
            tracker.update(counts: [:], at: start.addingTimeInterval(6)).isEmpty
        )
    }

    /// A brand-new composer's first appearance is a baseline, not growth — its
    /// rows only count as activity once they increase.
    func testNewComposerNeedsASecondSampleBeforeCounting() {
        var tracker = CursorActivityTracker()
        _ = tracker.update(counts: ["old": 10], at: start)

        XCTAssertTrue(
            tracker.update(
                counts: ["old": 10, "new": 5],
                at: start.addingTimeInterval(4)
            ).isEmpty
        )
        XCTAssertEqual(
            tracker.update(
                counts: ["old": 10, "new": 9],
                at: start.addingTimeInterval(8)
            ),
            ["new"]
        )
    }

    // MARK: - Wiring into the session

    func testStreamingComposerBecomesAWorkingSession() throws {
        let header = CursorComposerHeader(
            composerId: composer,
            lastUpdatedAt: start.addingTimeInterval(-600)
        )
        let metadata = CursorComposerMetadata(
            composerId: composer,
            status: "completed",
            unifiedMode: "agent"
        )

        // Even with a stale `completed` status in the blob — which is exactly
        // what the live store held mid-run — streaming wins.
        let session = try XCTUnwrap(
            CursorSessionMapper.session(
                metadata: metadata,
                header: header,
                isStreaming: true,
                observedAt: start
            )
        )
        XCTAssertEqual(session.state, .working)

        // A live session is stamped now, not with Cursor's turn-boundary
        // timestamp, so the reducer cannot reject it as stale.
        XCTAssertEqual(session.updatedAt, start)
    }

    func testNonStreamingComposerKeepsItsReportedState() throws {
        let header = CursorComposerHeader(
            composerId: composer,
            lastUpdatedAt: start.addingTimeInterval(-600)
        )
        let session = try XCTUnwrap(
            CursorSessionMapper.session(
                metadata: CursorComposerMetadata(composerId: composer, status: "completed"),
                header: header,
                isStreaming: false,
                observedAt: start
            )
        )
        XCTAssertEqual(session.state, .completed)
        XCTAssertEqual(session.updatedAt, start.addingTimeInterval(-600))
    }

    /// A blocking approval still outranks streaming: the composer cannot make
    /// progress until the user answers.
    func testBlockingActionStillOutranksStreaming() {
        let state = CursorSessionMapper.state(
            metadata: CursorComposerMetadata(composerId: composer),
            header: CursorComposerHeader(
                composerId: composer,
                hasBlockingPendingActions: true
            ),
            isStreaming: true
        )
        XCTAssertEqual(state, .waitingPermission)
    }
}
