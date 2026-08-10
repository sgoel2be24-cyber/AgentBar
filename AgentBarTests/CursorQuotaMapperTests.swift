import XCTest
@testable import AgentBar

/// Cursor is the first provider that reports both sides of the pair, so these
/// tests pin the provenance: its counts must render as exact, never as the
/// badged plan estimate the Codex path produces.
final class CursorQuotaMapperTests: XCTestCase {

    /// Verbatim shape of the live `/api/usage-summary` response captured on
    /// 2026-08-10, so a schema change breaks a test rather than the app.
    private let liveResponse = """
    {
      "billingCycleStart": "2026-08-06T15:54:28.000Z",
      "billingCycleEnd": "2026-09-06T15:54:28.000Z",
      "membershipType": "express",
      "limitType": "user",
      "isUnlimited": false,
      "individualUsage": {
        "plan": {
          "enabled": true,
          "used": 13,
          "limit": 2500,
          "remaining": 2487,
          "autoPercentUsed": 0.26,
          "apiPercentUsed": 0,
          "totalPercentUsed": 0.26
        },
        "onDemand": { "enabled": false, "used": 0, "limit": null, "remaining": null }
      },
      "teamUsage": {}
    }
    """

    private func decodeLive() throws -> CursorUsageSummaryResponse {
        try JSONDecoder().decode(
            CursorUsageSummaryResponse.self,
            from: Data(liveResponse.utf8)
        )
    }

    func testLiveResponseDecodes() throws {
        let response = try decodeLive()
        XCTAssertEqual(response.membershipType, "express")
        XCTAssertEqual(response.effectiveUsage?.plan?.used, 13)
        XCTAssertEqual(response.effectiveUsage?.plan?.limit, 2500)
    }

    func testReportedPairIsExactAndProviderReported() throws {
        let snapshot = CursorQuotaMapper.snapshot(from: try decodeLive(), observedAt: Date())

        XCTAssertEqual(snapshot.provider, .cursor)
        XCTAssertEqual(snapshot.plan, "Start plan")
        XCTAssertEqual(snapshot.provenance.confidence, .exact)
        XCTAssertEqual(snapshot.provenance.integration, .cursorAccount)

        let amount = try XCTUnwrap(snapshot.buckets.first?.primary?.amount)
        XCTAssertEqual(amount.used, 13)
        XCTAssertEqual(amount.total, 2500)
        XCTAssertEqual(amount.unit, .requests)
        XCTAssertEqual(amount.provenance, .providerReported)
    }

    /// The pair must reach the row as an unbadged `13 / 2500`, which is what
    /// separates it from an estimate.
    func testRowSlotRendersTheExactPairWithoutAnEstimateBadge() throws {
        let snapshot = CursorQuotaMapper.snapshot(from: try decodeLive(), observedAt: Date())
        let amount = try XCTUnwrap(snapshot.buckets.first?.primary?.amount)

        let display = TokenUsageAvailability.resolve(amount: amount, confidence: .exact)
        // Requests are not tokens, so the token resolver correctly declines.
        XCTAssertEqual(display, .notTokenBased)

        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: display,
            unit: .requests,
            used: amount.used,
            total: amount.total ?? 0
        )
        XCTAssertEqual(slot, .pair(text: "13 / 2500", isEstimated: false))
        XCTAssertFalse(slot.isEstimated)
    }

    func testBillingCycleBecomesTheResetAndWindowLength() throws {
        let snapshot = CursorQuotaMapper.snapshot(from: try decodeLive(), observedAt: Date())
        let window = try XCTUnwrap(snapshot.buckets.first?.primary)

        let expectedReset = DateUtils.parseISO8601("2026-09-06T15:54:28.000Z")
        XCTAssertEqual(window.resetsAt, expectedReset)
        // A ~31 day cycle, expressed in minutes.
        let minutes = try XCTUnwrap(window.durationMinutes)
        XCTAssertEqual(minutes, 31 * 24 * 60, accuracy: 60)
        XCTAssertEqual(window.durationLabel, "31d")
    }

    /// Cursor's reported percentage is not `used / limit` — it was exactly half
    /// of it in both live captures, and Cursor's own UI shows the reported
    /// figure. AgentBar reports what Cursor reports so the two agree.
    func testReportedPercentWinsOverTheDerivedRatio() {
        // The second live capture: 593/2500 is 23.72%, Cursor said 11.86 and
        // displayed "12%".
        XCTAssertEqual(
            CursorQuotaMapper.usedPercent(reported: 11.86, used: 593, limit: 2500),
            12
        )
        XCTAssertEqual(
            CursorQuotaMapper.usedPercent(reported: 0.26, used: 13, limit: 2500),
            0
        )
    }

    func testDerivedPercentIsUsedOnlyWhenNoneIsReported() {
        XCTAssertEqual(
            CursorQuotaMapper.usedPercent(reported: nil, used: 1_250, limit: 2500),
            50
        )
        XCTAssertEqual(CursorQuotaMapper.derivedPercent(used: 2_500, limit: 2500), 100)
    }

    func testPercentIsClampedAndSafeWithoutALimit() {
        XCTAssertEqual(
            CursorQuotaMapper.usedPercent(reported: 150, used: 1, limit: 1),
            100
        )
        XCTAssertEqual(CursorQuotaMapper.derivedPercent(used: 5_000, limit: 2500), 100)
        XCTAssertEqual(CursorQuotaMapper.derivedPercent(used: -5, limit: 2500), 0)
        XCTAssertEqual(CursorQuotaMapper.derivedPercent(used: 10, limit: 0), 0)
    }

    /// A disagreement must be disclosed rather than silently rendered.
    func testDisagreementBetweenPercentAndPairIsDisclosed() {
        let explanation = CursorQuotaMapper.percentExplanation(
            reported: 11.86,
            used: 593,
            limit: 2500
        )
        XCTAssertNotNil(explanation)
        XCTAssertTrue(explanation!.contains("11.86"))
        XCTAssertTrue(explanation!.contains("593"))

        // Agreement needs no disclosure.
        XCTAssertNil(
            CursorQuotaMapper.percentExplanation(reported: 50, used: 1_250, limit: 2500)
        )
        XCTAssertNil(
            CursorQuotaMapper.percentExplanation(reported: nil, used: 1, limit: 2)
        )
    }

    /// End-to-end on the live payload: the window shows Cursor's own 12%.
    func testLiveSnapshotUsesCursorsOwnPercentage() throws {
        let json = liveResponse.replacingOccurrences(of: "\"used\": 13", with: "\"used\": 593")
            .replacingOccurrences(of: "\"totalPercentUsed\": 0.26", with: "\"totalPercentUsed\": 11.86")
        let response = try JSONDecoder().decode(
            CursorUsageSummaryResponse.self,
            from: Data(json.utf8)
        )
        let snapshot = CursorQuotaMapper.snapshot(from: response, observedAt: Date())
        let window = try XCTUnwrap(snapshot.buckets.first?.primary)
        XCTAssertEqual(window.usedPercent, 12)
        XCTAssertEqual(window.amount?.used, 593)
        XCTAssertEqual(window.amount?.total, 2500)
    }

    /// An unlimited or unreported allowance yields a used count with no
    /// denominator rather than a fabricated one.
    func testMissingLimitProducesNoTotal() {
        let bucket = CursorUsageBucket(
            enabled: true,
            used: 42,
            limit: nil,
            remaining: nil,
            totalPercentUsed: nil,
            autoPercentUsed: nil,
            apiPercentUsed: nil
        )
        let window = CursorQuotaMapper.window(from: bucket, start: nil, end: nil)
        XCTAssertEqual(window?.amount?.used, 42)
        XCTAssertNil(window?.amount?.total)
        XCTAssertEqual(window?.usedPercent, 0)
    }

    func testZeroLimitIsTreatedAsNoLimit() {
        let bucket = CursorUsageBucket(
            enabled: true,
            used: 1,
            limit: 0,
            remaining: nil,
            totalPercentUsed: nil,
            autoPercentUsed: nil,
            apiPercentUsed: nil
        )
        XCTAssertNil(bucket.usableLimit)
        XCTAssertNil(CursorQuotaMapper.window(from: bucket, start: nil, end: nil)?.amount?.total)
    }

    /// No usable bucket must read as `Unavailable`, never as a confident 0%.
    func testMissingBucketProducesAnUnavailableSnapshot() throws {
        let json = """
        { "membershipType": "express", "individualUsage": {}, "teamUsage": {} }
        """
        let response = try JSONDecoder().decode(
            CursorUsageSummaryResponse.self,
            from: Data(json.utf8)
        )
        let snapshot = CursorQuotaMapper.snapshot(from: response, observedAt: Date())
        XCTAssertEqual(snapshot.provenance.confidence, .unavailable)
        XCTAssertFalse(snapshot.isAvailable)
    }

    /// On-demand spend is a separate allowance and must never be folded into
    /// the included window.
    func testDisabledOnDemandProducesNoSecondWindow() throws {
        let snapshot = CursorQuotaMapper.snapshot(from: try decodeLive(), observedAt: Date())
        XCTAssertNil(snapshot.buckets.first?.secondary)
    }

    func testEnabledOnDemandBecomesItsOwnWindow() throws {
        let json = """
        {
          "billingCycleStart": "2026-08-06T15:54:28.000Z",
          "billingCycleEnd": "2026-09-06T15:54:28.000Z",
          "membershipType": "pro",
          "individualUsage": {
            "plan": { "enabled": true, "used": 100, "limit": 500 },
            "onDemand": { "enabled": true, "used": 7, "limit": 50 }
          }
        }
        """
        let response = try JSONDecoder().decode(
            CursorUsageSummaryResponse.self,
            from: Data(json.utf8)
        )
        let snapshot = CursorQuotaMapper.snapshot(from: response, observedAt: Date())
        let secondary = try XCTUnwrap(snapshot.buckets.first?.secondary)
        XCTAssertEqual(secondary.amount?.used, 7)
        XCTAssertEqual(secondary.amount?.total, 50)
        XCTAssertEqual(snapshot.plan, "Pro")
    }

    func testWindowMinutesRejectsAnInvalidCycle() {
        let start = Date()
        XCTAssertNil(CursorQuotaMapper.windowMinutes(start: start, end: start))
        XCTAssertNil(CursorQuotaMapper.windowMinutes(start: start, end: nil))
        XCTAssertNil(
            CursorQuotaMapper.windowMinutes(
                start: start,
                end: start.addingTimeInterval(-60)
            )
        )
    }
}
