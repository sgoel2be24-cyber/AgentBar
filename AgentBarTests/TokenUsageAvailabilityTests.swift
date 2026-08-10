import XCTest
@testable import AgentBar

final class TokenUsageAvailabilityTests: XCTestCase {

    // MARK: - Provenance table

    func testCodexTokenTotalsAreClassifiedAsPlanEstimates() {
        XCTAssertEqual(
            TokenUsageAvailability.amountProvenance(for: .codex, unit: .tokens),
            .planEstimate
        )
    }

    func testNoServiceCurrentlyReportsAnExactTokenAllowance() {
        for service in ServiceType.allCases {
            XCTAssertEqual(
                TokenUsageAvailability.amountProvenance(for: service, unit: .tokens),
                .planEstimate,
                "\(service) must not claim a provider-reported token allowance."
            )
        }
    }

    func testNonTokenUnitsAreUnaffected() {
        for unit in [UsageUnit.requests, .percent, .dollars] {
            XCTAssertEqual(
                TokenUsageAvailability.amountProvenance(for: .cursor, unit: unit),
                .providerReported
            )
        }
    }

    // MARK: - Window resolution

    func testProviderReportedTokenPairRendersExactly() {
        let display = TokenUsageAvailability.resolve(
            amount: QuotaAmount(
                used: 120_000,
                total: 400_000,
                unit: .tokens,
                provenance: .providerReported
            ),
            confidence: .exact
        )

        XCTAssertTrue(display.isExact)
        XCTAssertEqual(display.label, "120K / 400K")
        XCTAssertNil(display.disclosure)
    }

    func testPlanEstimateRendersOnlyAsAVisiblyLabelledEstimate() {
        let display = TokenUsageAvailability.resolve(
            amount: QuotaAmount(
                used: 9_200_000,
                total: 10_000_000,
                unit: .tokens,
                provenance: .planEstimate
            ),
            confidence: .exact
        )

        XCTAssertEqual(
            display,
            .estimated(used: 9_200_000, total: 10_000_000, basis: .configuredPlanAllowance)
        )
        XCTAssertFalse(display.isExact, "A derived pair must never claim exactness.")
        XCTAssertTrue(display.isEstimated)
        XCTAssertNil(
            display.label,
            "The exact-only accessor must stay empty for a derived pair."
        )
        XCTAssertEqual(display.amountLabel, "9.2M / 10.0M")
        XCTAssertEqual(display.estimateBadge, "est.")
        XCTAssertTrue(
            display.explanation?.contains("Estimated") ?? false,
            "The basis must be explained wherever the pair is shown."
        )
    }

    func testEveryPrintablePairIsEitherExactOrCarriesAnEstimateBadge() {
        let displays: [TokenUsageDisplay] = [
            .exact(used: 1, total: 2),
            .estimated(used: 1, total: 2, basis: .configuredPlanAllowance),
            .unavailable(.noReportedAllowance),
            .notTokenBased
        ]

        for display in displays where display.amountLabel != nil {
            XCTAssertTrue(
                display.isExact || display.estimateBadge != nil,
                "\(display) prints numbers without being exact or badged."
            )
        }
    }

    func testAnEstimateIsNotDerivedFromAnUnavailableSnapshot() {
        let display = TokenUsageAvailability.resolve(
            amount: QuotaAmount(
                used: 9_200_000,
                total: 10_000_000,
                unit: .tokens,
                provenance: .planEstimate
            ),
            confidence: .unavailable
        )

        XCTAssertEqual(display, .unavailable(.snapshotNotExact))
        XCTAssertNil(display.amountLabel)
    }

    func testPlanEstimateWithoutAnAllowanceStaysUnavailable() {
        let display = TokenUsageAvailability.resolve(
            amount: QuotaAmount(
                used: 9_200_000,
                total: nil,
                unit: .tokens,
                provenance: .planEstimate
            ),
            confidence: .exact
        )

        XCTAssertEqual(display, .unavailable(.noReportedAllowance))
        XCTAssertNil(display.amountLabel)
        XCTAssertEqual(display.compactDisclosure, "tokens n/a")
    }

    func testEstimatedOrStaleSnapshotsNeverRenderATokenPair() {
        for confidence in [DataConfidence.estimated, .stale, .unavailable] {
            let display = TokenUsageAvailability.resolve(
                amount: QuotaAmount(
                    used: 10,
                    total: 100,
                    unit: .tokens,
                    provenance: .providerReported
                ),
                confidence: confidence
            )
            XCTAssertEqual(display, .unavailable(.snapshotNotExact))
            XCTAssertNil(display.label)
        }
    }

    func testAUsedCountWithoutAnAllowanceIsNotAPair() {
        let display = TokenUsageAvailability.resolve(
            amount: QuotaAmount(
                used: 5_000,
                total: nil,
                unit: .tokens,
                provenance: .providerReported
            ),
            confidence: .exact
        )
        XCTAssertEqual(display, .unavailable(.noReportedAllowance))
    }

    func testPercentAndRequestWindowsAreNotTokenBased() {
        for unit in [QuotaUnit.percent, .requests, .dollars] {
            let display = TokenUsageAvailability.resolve(
                amount: QuotaAmount(used: 10, total: 100, unit: unit),
                confidence: .exact
            )
            XCTAssertEqual(display, .notTokenBased)
            XCTAssertNil(display.disclosure, "\(unit) must not show a token disclosure.")
        }
    }

    func testWindowWithoutAnAmountIsNotTokenBased() {
        let window = QuotaWindow(usedPercent: 56, durationMinutes: 300)
        XCTAssertEqual(
            TokenUsageAvailability.resolve(window: window, confidence: .exact),
            .notTokenBased
        )
    }

    // MARK: - Legacy metric resolution

    func testLegacyCodexTokenMetricRendersAsABadgedEstimate() {
        let metric = UsageMetric(
            used: 9_200_000,
            total: 10_000_000,
            unit: .tokens,
            resetTime: nil
        )
        let display = TokenUsageAvailability.resolve(metric: metric, service: .codex)

        XCTAssertTrue(display.isEstimated)
        XCTAssertFalse(display.isExact)
        XCTAssertNil(display.label)
        XCTAssertEqual(display.amountLabel, "9.2M / 10.0M")
        XCTAssertEqual(display.estimateBadge, "est.")
    }

    /// The Codex `Custom` plan configures no allowance, so there is no
    /// denominator to estimate against and nothing may be printed.
    func testLegacyCodexTokenMetricWithoutAConfiguredAllowanceStaysUnavailable() {
        let metric = UsageMetric(used: 9_200_000, total: 0, unit: .tokens, resetTime: nil)
        let display = TokenUsageAvailability.resolve(metric: metric, service: .codex)

        XCTAssertEqual(display, .unavailable(.noReportedAllowance))
        XCTAssertNil(display.amountLabel)
    }

    func testLegacyPercentMetricKeepsItsExistingRendering() {
        let metric = UsageMetric(used: 42, total: 100, unit: .percent, resetTime: nil)
        XCTAssertEqual(
            TokenUsageAvailability.resolve(metric: metric, service: .claude),
            .notTokenBased
        )
    }

    func testLegacyRequestMetricKeepsItsExistingRendering() {
        let metric = UsageMetric(used: 120, total: 500, unit: .requests, resetTime: nil)
        XCTAssertEqual(
            TokenUsageAvailability.resolve(metric: metric, service: .cursor),
            .notTokenBased
        )
    }

    // MARK: - Projection integration

    func testLegacyCodexProjectionMarksTokenAmountsAsPlanEstimates() {
        let usage = UsageData(
            service: .codex,
            fiveHourUsage: UsageMetric(
                used: 5_000_000,
                total: 10_000_000,
                unit: .tokens,
                resetTime: nil
            ),
            weeklyUsage: nil,
            lastUpdated: Date(),
            isAvailable: true
        )

        let snapshot = QuotaProjection.snapshot(from: usage)
        let amount = snapshot.buckets.first?.primary?.amount

        XCTAssertEqual(amount?.provenance, .planEstimate)
        XCTAssertNil(
            QuotaProjection.amountLabel(for: amount),
            "A plan-estimated token amount must not produce a used/total label."
        )
    }

    func testChipsExposeABadgedEstimateRatherThanABareTokenPair() throws {
        let usage = UsageData(
            service: .codex,
            fiveHourUsage: UsageMetric(
                used: 5_000_000,
                total: 10_000_000,
                unit: .tokens,
                resetTime: nil
            ),
            weeklyUsage: nil,
            lastUpdated: Date(),
            isAvailable: true
        )
        let snapshot = QuotaProjection.snapshot(from: usage, confidence: .exact)

        let chip = try XCTUnwrap(QuotaProjection.chips(from: snapshot).first)
        XCTAssertNil(
            chip.amountLabel,
            "A derived pair must not leak through the unlabelled amount label."
        )
        XCTAssertFalse(chip.tokenUsage.isExact)
        XCTAssertTrue(chip.tokenUsage.isEstimated)
        XCTAssertEqual(chip.amountSlot, .pair(text: "5.0M / 10.0M", isEstimated: true))
        XCTAssertEqual(chip.valueLabel, "50%", "The truthful percentage stays.")
        XCTAssertTrue(
            chip.accessibilityLabel(at: Date()).contains("estimated 5.0M / 10.0M tokens"),
            "VoiceOver must hear that the pair is estimated."
        )
    }

    // MARK: - Row slots

    func testExactPairFillsTheSlotWithoutAnEstimateFlag() {
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: .exact(used: 120_000, total: 400_000),
            unit: .tokens,
            used: 120_000,
            total: 400_000
        )
        XCTAssertEqual(slot, .pair(text: "120K / 400K", isEstimated: false))
        XCTAssertFalse(slot.isEstimated)
    }

    func testEstimatedPairFillsTheSlotAndIsFlaggedForTheBadge() {
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: .estimated(
                used: 9_200_000,
                total: 10_000_000,
                basis: .configuredPlanAllowance
            ),
            unit: .tokens,
            used: 9_200_000,
            total: 10_000_000
        )
        XCTAssertEqual(slot, .pair(text: "9.2M / 10.0M", isEstimated: true))
        XCTAssertTrue(slot.isEstimated)
        XCTAssertEqual(
            UsageAmountSlotView.accessibilityLabel(for: slot),
            "estimated 9.2M / 10.0M"
        )
    }

    func testUnavailableTokensUseTheCompactDisclosure() {
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: .unavailable(.noReportedAllowance),
            unit: .tokens,
            used: 100,
            total: 0
        )
        XCTAssertEqual(slot, .unavailable(text: "tokens n/a"))
    }

    /// A percent window already prints its percentage at the trailing edge, so
    /// the slot must disclose the missing token counts instead of repeating it.
    func testPercentWindowDisclosesInsteadOfRepeatingItsPercentage() {
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: .notTokenBased,
            unit: .percent,
            used: 42,
            total: 100
        )
        XCTAssertEqual(slot, .unavailable(text: "tokens n/a"))
        XCTAssertNotNil(
            TokenUsageAvailability.explanation(tokenUsage: .notTokenBased, slot: slot),
            "The compact disclosure must always be explainable in the tooltip."
        )
    }

    func testRequestWindowKeepsItsUsedOverTotalPair() {
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: .notTokenBased,
            unit: .requests,
            used: 120,
            total: 500
        )
        XCTAssertEqual(slot, .pair(text: "120 / 500", isEstimated: false))
    }

    func testCountWithoutADenominatorStandsAlone() {
        XCTAssertEqual(
            TokenUsageAvailability.amountSlot(
                tokenUsage: .notTokenBased,
                unit: .requests,
                used: 120,
                total: 0
            ),
            .pair(text: "120 used", isEstimated: false)
        )
        XCTAssertEqual(
            TokenUsageAvailability.amountSlot(
                tokenUsage: .notTokenBased,
                unit: .requests,
                used: 0,
                total: 0
            ),
            .empty
        )
    }

    // MARK: - Codex plan allowance

    func testCodexAllowancePrefersTheAccountReportedPlan() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "allowance-\(UUID().uuidString)"))
        defaults.set(CodexPlan.pro.rawValue, forKey: "codexPlan")

        let allowance = try XCTUnwrap(
            CodexTokenAllowance.resolve(reportedPlanName: "Plus", defaults: defaults)
        )

        XCTAssertEqual(allowance.fiveHourTokens, CodexPlan.plus.fiveHourTokenLimit)
        XCTAssertEqual(allowance.weeklyTokens, CodexPlan.plus.weeklyTokenLimit)
    }

    func testCodexAllowanceFallsBackToTheConfiguredPlan() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "allowance-\(UUID().uuidString)"))
        defaults.set(CodexPlan.pro.rawValue, forKey: "codexPlan")

        let allowance = try XCTUnwrap(
            CodexTokenAllowance.resolve(reportedPlanName: nil, defaults: defaults)
        )

        XCTAssertEqual(allowance.fiveHourTokens, CodexPlan.pro.fiveHourTokenLimit)
    }

    func testCodexAllowanceIsAbsentWhenNoPlanConfiguresNumbers() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "allowance-\(UUID().uuidString)"))
        defaults.set(CodexPlan.custom.rawValue, forKey: "codexPlan")

        XCTAssertNil(CodexTokenAllowance.resolve(reportedPlanName: "Custom", defaults: defaults))
        XCTAssertNil(CodexTokenAllowance(plan: .custom))
    }

    func testCodexAllowanceMapsWindowLengthsWithoutGuessing() throws {
        let allowance = try XCTUnwrap(CodexTokenAllowance(plan: .plus))

        XCTAssertEqual(allowance.tokens(forWindowMinutes: 300), CodexPlan.plus.fiveHourTokenLimit)
        XCTAssertEqual(allowance.tokens(forWindowMinutes: 10_080), CodexPlan.plus.weeklyTokenLimit)
        XCTAssertNil(
            allowance.tokens(forWindowMinutes: nil),
            "A window with no reported length must get no allowance."
        )
        XCTAssertNil(allowance.tokens(forWindowMinutes: 0))
    }

    func testMultiWindowProviderSemanticsArePreservedPerWindow() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "codex",
                    primary: QuotaWindow(usedPercent: 30, durationMinutes: 300),
                    secondary: QuotaWindow(usedPercent: 70, durationMinutes: 10_080)
                )
            ],
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: Date()
        )

        let chips = QuotaProjection.chips(from: snapshot)

        XCTAssertEqual(chips.map(\.windowLabel), ["5h", "7d"])
        XCTAssertEqual(chips.map(\.usedPercent), [30, 70])
        // Neither window is combined into the other, and neither invents tokens.
        for chip in chips {
            XCTAssertEqual(chip.tokenUsage, .notTokenBased)
        }
    }

    func testDecodingAnUnlabelledAmountFailsClosedToPlanEstimate() throws {
        let json = Data(#"{"used":120000,"total":400000,"unit":"tokens"}"#.utf8)
        let amount = try JSONDecoder().decode(QuotaAmount.self, from: json)

        XCTAssertEqual(amount.provenance, .planEstimate)
        let display = TokenUsageAvailability.resolve(amount: amount, confidence: .exact)
        XCTAssertFalse(
            display.isExact,
            "An unlabelled payload must never be promoted to an exact token pair."
        )
        XCTAssertTrue(display.isEstimated)
        XCTAssertEqual(display.estimateBadge, "est.")
    }

    func testEveryUnavailableReasonUsesTheSameShortDisclosure() {
        for reason in TokenUsageUnavailableReason.allCases {
            XCTAssertEqual(reason.disclosure, "Token count unavailable")
        }
    }
}
