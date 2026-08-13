import Foundation

/// Detects which agent conversations are currently producing output.
///
/// Shared by Cursor (bubble rows) and Antigravity (trajectory steps): both
/// editors write conversation rows as their agent streams, and neither exposes
/// a usable "is generating" flag on disk.
///
/// # Why growth, and not a flag
///
/// Cursor's `composerData.generatingBubbleIds` is the obvious signal and it does
/// not work: it stays empty on disk **even while an agent is mid-stream**,
/// because Cursor holds it in memory. Verified against a live agent run on
/// 2026-08-11, where every one of twenty composers reported zero generating
/// bubbles while one of them was visibly streaming.
///
/// What that run did show was the `bubbleId:<composerId>:…` rows growing
/// steadily — roughly five new rows every four seconds:
///
/// ```
/// 16:33:53  a0dbebf4  bubbles=463  gen=0
/// 16:33:57  a0dbebf4  bubbles=468  gen=0
/// 16:34:01  a0dbebf4  bubbles=473  gen=0
/// ```
///
/// So growth between two polls is positive evidence that a composer is working.
/// This is still "never infer working from silence": silence produces no growth
/// and therefore no working state.
struct AgentActivityTracker: Sendable {

    /// How long a composer keeps its working state after its last new row.
    ///
    /// Rows do not arrive on a metronome — a tool call or a long think can pause
    /// them — so a short grace stops the card flickering between working and
    /// finished mid-turn. The cost is that a card can linger for up to this long
    /// after a turn really ends, which is the better direction to err in: the
    /// alternative is a card that never appears at all.
    static let activityGrace: TimeInterval = 25

    private var counts: [String: Int] = [:]
    private var lastGrowthAt: [String: Date] = [:]

    init() {}

    /// Folds in a fresh set of per-composer row counts and returns the
    /// composers considered to be working.
    ///
    /// The first call establishes a baseline and reports nobody working: with no
    /// previous counts there is no growth to observe, and assuming activity from
    /// a first sighting is exactly the kind of guess this integration avoids.
    /// The next poll, two seconds later, picks up any real streaming.
    mutating func update(counts newCounts: [String: Int], at now: Date) -> Set<String> {
        for (composer, count) in newCounts {
            if let previous = counts[composer], count > previous {
                lastGrowthAt[composer] = now
            }
        }
        counts = newCounts

        // A composer Cursor has deleted should not keep a growth timestamp.
        lastGrowthAt = lastGrowthAt.filter { newCounts.keys.contains($0.key) }

        return Set(
            lastGrowthAt
                .filter { now.timeIntervalSince($0.value) <= Self.activityGrace }
                .keys
        )
    }

    /// When this composer last produced a new row, or `nil` if it never has in
    /// this process's lifetime.
    ///
    /// Used as the session's `updatedAt`. It is monotonic — it advances while
    /// rows arrive and then freezes — which is what keeps the reducer accepting
    /// the transition out of `working`. Stamping the observation time instead
    /// made a live session carry a timestamp that later *went backwards* to
    /// Cursor's turn-boundary value, and the reducer dropped every subsequent
    /// update as stale, freezing the card on `working` indefinitely.
    func lastActivityAt(for composer: String) -> Date? {
        lastGrowthAt[composer]
    }

    /// Test seam: the composers that would be reported working at `now` without
    /// folding in new counts.
    func workingComposers(at now: Date) -> Set<String> {
        Set(
            lastGrowthAt
                .filter { now.timeIntervalSince($0.value) <= Self.activityGrace }
                .keys
        )
    }
}
