import XCTest
@testable import AgentBar

final class QuotaProjectionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_775_000_000)

    // MARK: - Legacy seam

    func testLegacyTokenRowRoundTripsThroughTheProviderShapedSnapshot() {
        let original = UsageData(
            service: .codex,
            fiveHourUsage: UsageMetric(
                used: 120_000,
                total: 400_000,
                unit: .tokens,
                resetTime: now.addingTimeInterval(3_600)
            ),
            weeklyUsage: UsageMetric(
                used: 2_000_000,
                total: 8_000_000,
                unit: .tokens,
                resetTime: now.addingTimeInterval(86_400)
            ),
            lastUpdated: now,
            isAvailable: true,
            planName: "Pro"
        )

        let snapshot = QuotaProjection.snapshot(from: original)
        let projected = QuotaProjection.usageData(from: snapshot)

        XCTAssertEqual(projected?.service, .codex)
        XCTAssertEqual(projected?.planName, "Pro")
        XCTAssertEqual(projected?.lastUpdated, now)
        XCTAssertEqual(projected?.isAvailable, true)
        XCTAssertEqual(projected?.fiveHourUsage.used, 120_000)
        XCTAssertEqual(projected?.fiveHourUsage.total, 400_000)
        XCTAssertEqual(projected?.fiveHourUsage.unit, .tokens)
        XCTAssertEqual(projected?.fiveHourUsage.resetTime, now.addingTimeInterval(3_600))
        XCTAssertEqual(projected?.weeklyUsage?.used, 2_000_000)
        XCTAssertEqual(projected?.weeklyUsage?.total, 8_000_000)
    }

    func testLegacyPercentRowRoundTripsAndKeepsSingleWindowServicesSingleWindowed() {
        let original = UsageData(
            service: .claude,
            fiveHourUsage: UsageMetric(used: 78, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: now,
            isAvailable: true,
            planName: "Max"
        )

        let snapshot = QuotaProjection.snapshot(from: original)
        let projected = QuotaProjection.usageData(from: snapshot)

        XCTAssertNil(snapshot.buckets.first?.secondary)
        XCTAssertEqual(projected?.fiveHourUsage.used, 78)
        XCTAssertEqual(projected?.fiveHourUsage.unit, .percent)
        XCTAssertNil(projected?.weeklyUsage)
    }

    func testLegacyWindowLabelsBecomeRealDurations() {
        let codex = QuotaProjection.snapshot(from: usage(service: .codex))
        XCTAssertEqual(codex.buckets.first?.primary?.durationMinutes, 300)
        XCTAssertEqual(codex.buckets.first?.secondary?.durationMinutes, 10_080)

        let gemini = QuotaProjection.snapshot(from: usage(service: .gemini, weekly: nil))
        XCTAssertEqual(gemini.buckets.first?.primary?.durationMinutes, 1_440)

        let cursor = QuotaProjection.snapshot(from: usage(service: .cursor, weekly: nil))
        XCTAssertEqual(cursor.buckets.first?.primary?.durationMinutes, 43_200)
    }

    func testUnavailableLegacyRowProducesNoBucketsAndNoFakeZero() {
        let unavailable = UsageData(
            service: .gemini,
            fiveHourUsage: UsageMetric(used: 0, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: now,
            isAvailable: false
        )

        let snapshot = QuotaProjection.snapshot(from: unavailable)

        XCTAssertTrue(snapshot.buckets.isEmpty)
        XCTAssertFalse(snapshot.isAvailable)
        XCTAssertEqual(snapshot.provenance.confidence, .unavailable)
        XCTAssertNil(QuotaProjection.usageData(from: snapshot))
        XCTAssertEqual(QuotaProjection.chips(from: snapshot).first?.valueLabel, "Unavailable")
    }

    func testLegacyProvidersAreLabelledEstimatedNotExact() {
        let snapshot = QuotaProjection.snapshot(from: usage(service: .codex))

        XCTAssertEqual(snapshot.provenance.confidence, .estimated)
        XCTAssertEqual(snapshot.provenance.integration, .legacyUsageProviders)
    }

    // MARK: - Chips

    func testMultiBucketSnapshotProducesOneChipPerWindow() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "account",
                    primary: QuotaWindow(
                        usedPercent: 62,
                        durationMinutes: 300,
                        resetsAt: now.addingTimeInterval(7_200)
                    ),
                    secondary: QuotaWindow(usedPercent: 41, durationMinutes: 10_080)
                ),
                QuotaBucket(
                    id: "team",
                    displayName: "Team",
                    primary: QuotaWindow(usedPercent: 88, durationMinutes: 43_200)
                )
            ],
            plan: "Pro",
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: now
        )

        let chips = QuotaProjection.chips(from: snapshot)

        XCTAssertEqual(chips.count, 3)
        XCTAssertEqual(chips.map(\.title), ["Codex · 5h", "Codex · 7d", "Codex · Team · 30d"])
        XCTAssertEqual(chips.map(\.usedPercent), [62, 41, 88])
        XCTAssertEqual(chips[0].resetLabel(at: now), "resets in 2h 0m")
        XCTAssertNil(chips[1].resetLabel(at: now))
        XCTAssertEqual(chips.map(\.id).count, Set(chips.map(\.id)).count, "Chip ids must be unique.")
    }

    func testChipDoesNotInventTotalsFromAPercentage() {
        let window = QuotaWindow(usedPercent: 62, durationMinutes: 300)
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [QuotaBucket(id: "account", primary: window)],
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: now
        )

        XCTAssertNil(QuotaProjection.chips(from: snapshot).first?.amountLabel)
        XCTAssertNil(QuotaProjection.amountLabel(for: QuotaAmount(used: 500, total: nil, unit: .percent)))
        XCTAssertEqual(
            QuotaProjection.amountLabel(for: QuotaAmount(used: 500, total: nil, unit: .requests)),
            "500 used"
        )
        XCTAssertEqual(
            QuotaProjection.amountLabel(for: QuotaAmount(used: 120_000, total: 400_000, unit: .tokens)),
            "120K / 400K"
        )
    }

    func testSnapshotPreservesCreditsSpendControlAndResetCredits() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "account",
                    primary: QuotaWindow(usedPercent: 10, durationMinutes: 300),
                    individualLimit: SpendControlLimit(limitAmount: "250.00", reached: false),
                    reachedType: "usage"
                )
            ],
            plan: "Pro",
            credits: CreditSummary(balance: "18.4200", isUnlimited: false),
            spendControlReached: false,
            resetCredits: ResetCreditSummary(available: 2),
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: now
        )

        // Decimal strings survive the round trip without float precision loss.
        XCTAssertEqual(snapshot.credits?.balance, "18.4200")
        XCTAssertEqual(snapshot.buckets.first?.individualLimit?.limitAmount, "250.00")
        XCTAssertEqual(snapshot.buckets.first?.reachedType, "usage")
        XCTAssertEqual(snapshot.resetCredits?.available, 2)
        XCTAssertEqual(snapshot.spendControlReached, false)
    }

    func testWindowDurationLabelsCoverMinutesHoursAndDays() {
        XCTAssertEqual(QuotaWindow(usedPercent: 0, durationMinutes: 45).durationLabel, "45m")
        XCTAssertEqual(QuotaWindow(usedPercent: 0, durationMinutes: 300).durationLabel, "5h")
        XCTAssertEqual(QuotaWindow(usedPercent: 0, durationMinutes: 10_080).durationLabel, "7d")
        XCTAssertNil(QuotaWindow(usedPercent: 0, durationMinutes: nil).durationLabel)
    }

    func testStoreIngestsLegacyUsageAndProjectsItBack() async {
        let store = await QuotaStore()
        let rows = [usage(service: .codex), usage(service: .claude, weekly: nil)]

        await store.ingestLegacyUsage(rows)

        let snapshots = await store.snapshots
        let projected = await store.legacyUsageData
        let chips = await store.chips
        XCTAssertEqual(snapshots.count, 2)
        XCTAssertEqual(Set(projected.map(\.service)), [.codex, .claude])
        XCTAssertFalse(chips.isEmpty)
    }

    // MARK: - Helpers

    private func usage(
        service: ServiceType,
        weekly: UsageMetric? = UsageMetric(used: 20, total: 100, unit: .percent, resetTime: nil)
    ) -> UsageData {
        UsageData(
            service: service,
            fiveHourUsage: UsageMetric(used: 40, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: weekly,
            lastUpdated: now,
            isAvailable: true,
            planName: nil
        )
    }
}
