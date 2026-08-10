import XCTest
@testable import AgentBar

/// Regression cover for Codex's 5h row showing the week's usage.
///
/// `CodexUsageProvider` filed `rate_limits.primary` under five-hour usage and
/// `secondary` under weekly, purely by slot. Codex reports the window length
/// explicitly, and the live journal on 2026-08-11 carried
/// `primary: {used_percent: 99.0, window_minutes: 10080}` with `secondary: null`
/// — a 7-day window in the primary slot. The weekly figure was therefore stored
/// as `codexUsageCache.fiveHour` (10080 minutes' worth of usage against the 5h
/// allowance) and the 7d row got nothing.
final class CodexWindowClassificationTests: XCTestCase {

    // MARK: - Classification

    /// The exact shape that reproduced the bug.
    func testSevenDayWindowInThePrimarySlotIsWeekly() {
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: 10_080, fallback: .fiveHour),
            .weekly
        )
    }

    func testFiveHourWindowIsFiveHour() {
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: 300, fallback: .weekly),
            .fiveHour
        )
    }

    func testDayBoundaryIsTheWeeklyThreshold() {
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: 1_439, fallback: .weekly),
            .fiveHour
        )
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: 1_440, fallback: .fiveHour),
            .weekly
        )
    }

    /// Older journals reported no length; those must keep the previous
    /// positional behaviour rather than being reclassified on a guess.
    func testMissingLengthFallsBackToTheSlot() {
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: nil, fallback: .fiveHour),
            .fiveHour
        )
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: nil, fallback: .weekly),
            .weekly
        )
        XCTAssertEqual(
            CodexWindowKind.classify(windowMinutes: 0, fallback: .weekly),
            .weekly
        )
    }

    // MARK: - Whole entries

    private func decode(_ json: String) throws -> CodexRateLimits {
        try JSONDecoder().decode(CodexRateLimits.self, from: Data(json.utf8))
    }

    /// Verbatim from the live journal.
    func testLiveJournalEntryClassifiesItsOnlyWindowAsWeekly() throws {
        let limits = try decode("""
        {"limit_id":"codex","limit_name":null,
         "primary":{"used_percent":99.0,"window_minutes":10080,"resets_at":1786832288},
         "secondary":null}
        """)
        let classified = limits.classifiedWindows

        XCTAssertEqual(classified.count, 1)
        XCTAssertEqual(classified.first?.kind, .weekly)
        XCTAssertEqual(classified.first?.window.used_percent, 99.0)
        XCTAssertTrue(
            classified.filter { $0.kind == .fiveHour }.isEmpty,
            "a 7-day window must not land in the five-hour bucket"
        )
    }

    func testConventionalEntryStillSplitsAcrossBothBuckets() throws {
        let limits = try decode("""
        {"limit_id":"codex",
         "primary":{"used_percent":40.0,"window_minutes":300,"resets_at":1786832288},
         "secondary":{"used_percent":12.0,"window_minutes":10080,"resets_at":1786932288}}
        """)
        let classified = limits.classifiedWindows

        XCTAssertEqual(classified.count, 2)
        XCTAssertEqual(
            classified.first(where: { $0.kind == .fiveHour })?.window.used_percent,
            40.0
        )
        XCTAssertEqual(
            classified.first(where: { $0.kind == .weekly })?.window.used_percent,
            12.0
        )
    }

    /// Both slots can describe the same kind of window; neither is dropped.
    func testTwoWeeklyWindowsBothLandInTheWeeklyBucket() throws {
        let limits = try decode("""
        {"limit_id":"codex",
         "primary":{"used_percent":50.0,"window_minutes":10080,"resets_at":1},
         "secondary":{"used_percent":70.0,"window_minutes":43200,"resets_at":2}}
        """)
        let weekly = limits.classifiedWindows.filter { $0.kind == .weekly }
        XCTAssertEqual(weekly.count, 2)
        XCTAssertTrue(limits.classifiedWindows.allSatisfy { $0.kind == .weekly })
    }

    func testEntryWithNoWindowsClassifiesNothing() throws {
        let limits = try decode("""
        {"limit_id":"codex","primary":null,"secondary":null}
        """)
        XCTAssertTrue(limits.classifiedWindows.isEmpty)
    }

    /// Legacy journals with no `window_minutes` keep the old split exactly.
    func testLegacyEntryWithoutLengthsKeepsPositionalSplit() throws {
        let limits = try decode("""
        {"limit_id":"codex",
         "primary":{"used_percent":40.0,"resets_at":1},
         "secondary":{"used_percent":12.0,"resets_at":2}}
        """)
        let classified = limits.classifiedWindows
        XCTAssertEqual(classified.count, 2)
        XCTAssertEqual(classified[0].kind, .fiveHour)
        XCTAssertEqual(classified[1].kind, .weekly)
    }
}
