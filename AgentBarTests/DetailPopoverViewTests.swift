import XCTest
import AppKit
import SwiftUI
@testable import AgentBar

@MainActor
final class DetailPopoverViewTests: XCTestCase {
    func testActivitySummaryOnlyAppearsForLiveOrAttentionWork() {
        XCTAssertFalse(
            AgentSectionsView.shouldShowActivitySummary(
                workingSessions: 0,
                attentionSessions: 0,
                pendingPermissions: 0
            )
        )
        XCTAssertTrue(
            AgentSectionsView.shouldShowActivitySummary(
                workingSessions: 1,
                attentionSessions: 0,
                pendingPermissions: 0
            )
        )
        XCTAssertTrue(
            AgentSectionsView.shouldShowActivitySummary(
                workingSessions: 0,
                attentionSessions: 1,
                pendingPermissions: 0
            )
        )
        XCTAssertTrue(
            AgentSectionsView.shouldShowActivitySummary(
                workingSessions: 0,
                attentionSessions: 0,
                pendingPermissions: 1
            )
        )
    }


    func testUsageAndLimitsStartsExpanded() {
        XCTAssertTrue(DetailPopoverView.usageLimitsStartsExpanded)
    }

    func testFooterTimestampIgnoresUnavailableFallbackRows() {
        let staleUnavailable = UsageData(
            service: .codex,
            fiveHourUsage: UsageMetric(used: 0, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: .distantPast,
            isAvailable: false
        )
        let expected = Date(timeIntervalSince1970: 1_775_000_000)
        let available = UsageData(
            service: .claude,
            fiveHourUsage: UsageMetric(used: 20, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: expected,
            isAvailable: true
        )

        XCTAssertEqual(
            DetailPopoverView.latestAvailableUsageDate(in: [staleUnavailable, available]),
            expected
        )
        XCTAssertNil(DetailPopoverView.latestAvailableUsageDate(in: [staleUnavailable]))
    }

    // MARK: - Section order

    func testSectionsAreComposedInTheRequiredOrder() {
        XCTAssertEqual(
            DetailPopoverView.sectionOrder,
            [.activity, .usageAndLimits, .recentlyActive, .footer]
        )
    }

    func testEverySectionIsComposedExactlyOnce() {
        let counts = Dictionary(
            grouping: DetailPopoverView.sectionOrder,
            by: { $0 }
        ).mapValues(\.count)

        XCTAssertEqual(counts[.recentlyActive], 1, "Recently active must not be rendered twice.")
        XCTAssertEqual(Set(DetailPopoverView.sectionOrder).count, PopoverSection.allCases.count)
        XCTAssertTrue(counts.values.allSatisfy { $0 == 1 })
    }

    func testRecentlyActiveComesAfterUsageAndLimits() throws {
        let order = DetailPopoverView.sectionOrder
        let usageIndex = try XCTUnwrap(order.firstIndex(of: .usageAndLimits))
        let recentIndex = try XCTUnwrap(order.firstIndex(of: .recentlyActive))
        let activityIndex = try XCTUnwrap(order.firstIndex(of: .activity))
        let footerIndex = try XCTUnwrap(order.firstIndex(of: .footer))

        XCTAssertLessThan(activityIndex, usageIndex)
        XCTAssertLessThan(usageIndex, recentIndex)
        XCTAssertLessThan(recentIndex, footerIndex)
    }

    func testActiveSectionsViewNoLongerRendersRecentSessions() {
        let recentOnly = AgentSessionStore(sessions: [finishedSession()])
        let view = AgentSectionsView(
            sessionStore: recentOnly,
            permissionStore: PermissionRequestStore(),
            quotaStore: QuotaStore()
        )
        let hostingView = NSHostingView(rootView: AnyView(view.frame(width: 380)))
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertEqual(recentOnly.recentSessions.count, 1)
        XCTAssertEqual(
            hostingView.fittingSize.height,
            0,
            "Recently active belongs to RecentActivitySectionView only."
        )
    }

    func testRecentActivitySectionRendersItsOwnRows() {
        let store = AgentSessionStore(sessions: [finishedSession()])
        let view = RecentActivitySectionView(sessionStore: store, now: Date())
        let hostingView = NSHostingView(rootView: AnyView(view.frame(width: 380)))
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(hostingView.fittingSize.height, 20)
    }

    // MARK: - Divider placement

    func testDividerNeverSitsAboveUsageAndLimits() {
        let plans = [
            PopoverContentPlan(
                hasActivityContent: true,
                hasUsageContent: true,
                hasRecentContent: true
            ),
            PopoverContentPlan(
                hasActivityContent: false,
                hasUsageContent: true,
                hasRecentContent: true
            ),
            PopoverContentPlan(
                hasActivityContent: false,
                hasUsageContent: true,
                hasRecentContent: false
            )
        ]

        for plan in plans {
            XCTAssertFalse(
                plan.showsDividerAboveUsageAndLimits,
                "Usage & limits must never carry a divider above it."
            )
        }
    }

    func testDividerSeparatesUsageAndLimitsFromRecentlyActive() {
        let plan = PopoverContentPlan(
            hasActivityContent: false,
            hasUsageContent: true,
            hasRecentContent: true
        )

        XCTAssertTrue(plan.showsDividerAboveRecentlyActive)
        XCTAssertEqual(plan.renderedSections, [.usageAndLimits, .recentlyActive])
    }

    func testDividerStillSeparatesWhenActiveAgentContentIsPresent() {
        let plan = PopoverContentPlan(
            hasActivityContent: true,
            hasUsageContent: true,
            hasRecentContent: true
        )

        XCTAssertTrue(plan.showsDividerAboveRecentlyActive)
        XCTAssertEqual(
            plan.renderedSections,
            [.activity, .usageAndLimits, .recentlyActive]
        )
    }

    /// With active-agent content but no usage rows, the divider still has a real
    /// section above it and so still belongs.
    func testDividerSurvivesWhenOnlyActiveAgentContentIsAbove() {
        let plan = PopoverContentPlan(
            hasActivityContent: true,
            hasUsageContent: false,
            hasRecentContent: true
        )

        XCTAssertTrue(plan.showsDividerAboveRecentlyActive)
        XCTAssertEqual(plan.renderedSections, [.activity, .recentlyActive])
    }

    func testNoDividerWhenRecentlyActiveHasNothingAboveOrNothingToShow() {
        let recentOnly = PopoverContentPlan(
            hasActivityContent: false,
            hasUsageContent: false,
            hasRecentContent: true
        )
        XCTAssertFalse(
            recentOnly.showsDividerAboveRecentlyActive,
            "A leading divider would separate nothing."
        )
        XCTAssertEqual(recentOnly.renderedSections, [.recentlyActive])

        let noRecent = PopoverContentPlan(
            hasActivityContent: true,
            hasUsageContent: true,
            hasRecentContent: false
        )
        XCTAssertFalse(noRecent.showsDividerAboveRecentlyActive)
        XCTAssertEqual(noRecent.renderedSections, [.activity, .usageAndLimits])

        let empty = PopoverContentPlan(
            hasActivityContent: false,
            hasUsageContent: false,
            hasRecentContent: false
        )
        XCTAssertFalse(empty.showsDividerAboveRecentlyActive)
        XCTAssertTrue(empty.renderedSections.isEmpty)
    }

    func testRecentSectionOnlyDrawsTheDividerWhenAsked() {
        let store = AgentSessionStore(sessions: [finishedSession()])

        let withoutDivider = NSHostingView(
            rootView: AnyView(
                RecentActivitySectionView(
                    sessionStore: store,
                    showsLeadingDivider: false,
                    now: Date()
                ).frame(width: 380)
            )
        )
        withoutDivider.layoutSubtreeIfNeeded()

        let withDivider = NSHostingView(
            rootView: AnyView(
                RecentActivitySectionView(
                    sessionStore: store,
                    showsLeadingDivider: true,
                    now: Date()
                ).frame(width: 380)
            )
        )
        withDivider.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(
            withDivider.fittingSize.height,
            withoutDivider.fittingSize.height,
            "The leading divider must add real height when it is requested."
        )
    }

    // MARK: - Usage section content detection

    func testUsageSectionContentDetectionDrivesTheDivider() {
        XCTAssertFalse(
            UsageAndLimitsSection.hasContent(
                legacyRows: 0,
                exactSnapshots: 0,
                unsupportedChips: 0
            )
        )
        XCTAssertTrue(
            UsageAndLimitsSection.hasContent(
                legacyRows: 1,
                exactSnapshots: 0,
                unsupportedChips: 0
            )
        )
        XCTAssertTrue(
            UsageAndLimitsSection.hasContent(
                legacyRows: 0,
                exactSnapshots: 1,
                unsupportedChips: 0
            )
        )
        XCTAssertTrue(
            UsageAndLimitsSection.hasContent(
                legacyRows: 0,
                exactSnapshots: 0,
                unsupportedChips: 1
            )
        )
    }

    func testActivityContentDetectionDrivesTheDivider() {
        XCTAssertFalse(
            AgentSectionsView.hasContent(
                attentionSessions: 0,
                workingSessions: 0,
                outstandingPermissions: 0
            )
        )
        for counts in [(1, 0, 0), (0, 1, 0), (0, 0, 1)] {
            XCTAssertTrue(
                AgentSectionsView.hasContent(
                    attentionSessions: counts.0,
                    workingSessions: counts.1,
                    outstandingPermissions: counts.2
                )
            )
        }
    }

    // MARK: - Token amounts in Usage & limits

    func testCodexRowShowsALabelledEstimatedTokenPairBesideThePercentage() throws {
        let allowance = try XCTUnwrap(CodexTokenAllowance(plan: .plus))
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "codex",
                    primary: QuotaWindow(
                        usedPercent: 92,
                        durationMinutes: 10_080,
                        amount: QuotaAmount(
                            used: allowance.weeklyTokens * 0.92,
                            total: allowance.weeklyTokens,
                            unit: .tokens,
                            provenance: .planEstimate
                        )
                    )
                )
            ],
            plan: "Plus",
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: Date()
        )

        let chip = try XCTUnwrap(QuotaProjection.chips(from: snapshot).first)
        XCTAssertEqual(chip.amountSlot, .pair(text: "9.2M / 10.0M", isEstimated: true))
        XCTAssertEqual(chip.valueLabel, "92%", "The reported percentage is untouched.")
        XCTAssertEqual(chip.windowLabel, "7d", "The reset window semantics are untouched.")

        let hostingView = NSHostingView(
            rootView: ProviderQuotaDetailRow(snapshot: snapshot, now: Date())
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 398, height: 120)
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hostingView.fittingSize.height, 30)
    }

    func testClaudePercentRowDisclosesInsteadOfRepeatingItsPercentage() {
        let metric = UsageMetric(used: 0, total: 100, unit: .percent, resetTime: nil)
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: TokenUsageAvailability.resolve(metric: metric, service: .claude),
            unit: metric.unit,
            used: metric.used,
            total: metric.total
        )

        XCTAssertEqual(slot, .unavailable(text: "tokens n/a"))

        let hostingView = NSHostingView(
            rootView: AnyView(
                MetricRow(label: "5h", metric: metric, service: .claude).frame(width: 380)
            )
        )
        hostingView.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(hostingView.fittingSize.height, 0)
    }

    func testCursorRequestRowKeepsItsExactUsedOverTotal() {
        let metric = UsageMetric(used: 0, total: 500, unit: .requests, resetTime: nil)
        let slot = TokenUsageAvailability.amountSlot(
            tokenUsage: TokenUsageAvailability.resolve(metric: metric, service: .cursor),
            unit: metric.unit,
            used: metric.used,
            total: metric.total
        )

        XCTAssertEqual(slot, .pair(text: "0 / 500", isEstimated: false))
        XCTAssertFalse(slot.isEstimated, "A request count is not an estimate.")
    }

    func testMultiWindowResetSemanticsSurviveTheTokenPair() throws {
        let allowance = try XCTUnwrap(CodexTokenAllowance(plan: .pro))
        let fiveHourReset = Date().addingTimeInterval(3_600)
        let weeklyReset = Date().addingTimeInterval(86_400 * 3)
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "codex",
                    primary: QuotaWindow(
                        usedPercent: 10,
                        durationMinutes: 300,
                        resetsAt: fiveHourReset,
                        amount: QuotaAmount(
                            used: allowance.fiveHourTokens * 0.10,
                            total: allowance.fiveHourTokens,
                            unit: .tokens,
                            provenance: .planEstimate
                        )
                    ),
                    secondary: QuotaWindow(
                        usedPercent: 70,
                        durationMinutes: 10_080,
                        resetsAt: weeklyReset,
                        amount: QuotaAmount(
                            used: allowance.weeklyTokens * 0.70,
                            total: allowance.weeklyTokens,
                            unit: .tokens,
                            provenance: .planEstimate
                        )
                    )
                )
            ],
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: Date()
        )

        let chips = QuotaProjection.chips(from: snapshot)

        XCTAssertEqual(chips.map(\.windowLabel), ["5h", "7d"])
        XCTAssertEqual(chips.map(\.usedPercent), [10, 70])
        XCTAssertEqual(chips[0].resetsAt, fiveHourReset)
        XCTAssertEqual(chips[1].resetsAt, weeklyReset)
        // Unlike windows keep their own denominators rather than being merged.
        XCTAssertEqual(chips[0].amountSlot, .pair(text: "1.0M / 10.0M", isEstimated: true))
        XCTAssertEqual(chips[1].amountSlot, .pair(text: "70.0M / 100.0M", isEstimated: true))
    }

    // MARK: - Recently active interaction

    func testCollapsedRecentListShowsTheShortSubsetAndExpandedShowsEverything() {
        XCTAssertEqual(
            RecentActivitySectionView.visibleCount(total: 9, isExpanded: false),
            RecentActivitySectionView.collapsedLimit
        )
        XCTAssertEqual(RecentActivitySectionView.visibleCount(total: 9, isExpanded: true), 9)
        // Expanded is no longer capped at an arbitrary window.
        XCTAssertEqual(RecentActivitySectionView.visibleCount(total: 40, isExpanded: true), 40)
        XCTAssertEqual(RecentActivitySectionView.visibleCount(total: 2, isExpanded: false), 2)
        XCTAssertEqual(RecentActivitySectionView.visibleCount(total: 0, isExpanded: false), 0)
    }

    /// The popover opens on the full recent list; clicking the header is what
    /// shortens it. This is the inverse of the usual disclosure default, so it
    /// is pinned rather than left to whoever next edits the view.
    func testRecentListStartsExpandedAndCollapsesToTheShortSubset() {
        XCTAssertTrue(RecentActivitySectionView.startsExpanded)

        let total = 24
        XCTAssertEqual(
            RecentActivitySectionView.visibleCount(
                total: total,
                isExpanded: RecentActivitySectionView.startsExpanded
            ),
            total,
            "opening the popover should show every recent chat"
        )
        XCTAssertEqual(
            RecentActivitySectionView.visibleCount(
                total: total,
                isExpanded: !RecentActivitySectionView.startsExpanded
            ),
            RecentActivitySectionView.collapsedLimit,
            "clicking the header should shorten it to three"
        )
    }

    /// The header must describe the action it will perform from its default
    /// state, which is now "collapse" rather than "show all".
    func testRecentHeaderDescribesCollapsingFromItsDefaultState() {
        XCTAssertEqual(
            RecentSectionHeader.accessibilityActionName(
                isExpanded: RecentActivitySectionView.startsExpanded
            ),
            "Collapse recent chats"
        )
        XCTAssertEqual(
            RecentSectionHeader.accessibilityValue(
                isExpanded: RecentActivitySectionView.startsExpanded
            ),
            "Expanded"
        )
    }

    func testRecentHeaderIsOperableAndDescribesItsStateForVoiceOver() {
        XCTAssertEqual(
            RecentSectionHeader.accessibilityLabel(count: 7),
            "Recently active, 7 chats"
        )
        XCTAssertEqual(
            RecentSectionHeader.accessibilityLabel(count: 1),
            "Recently active, 1 chat"
        )
        XCTAssertEqual(RecentSectionHeader.accessibilityValue(isExpanded: false), "Collapsed")
        XCTAssertEqual(RecentSectionHeader.accessibilityValue(isExpanded: true), "Expanded")
        XCTAssertEqual(
            RecentSectionHeader.accessibilityActionName(isExpanded: false),
            "Show all recent chats"
        )
        XCTAssertEqual(
            RecentSectionHeader.accessibilityActionName(isExpanded: true),
            "Collapse recent chats"
        )
    }

    func testRecentHeaderTogglesThroughItsBinding() {
        var isExpanded = false
        let binding = Binding(get: { isExpanded }, set: { isExpanded = $0 })
        let header = RecentSectionHeader(count: 5, isExpanded: binding)
        let hostingView = NSHostingView(rootView: AnyView(header.frame(width: 320)))
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(hostingView.fittingSize.height, 0)

        binding.wrappedValue = true
        XCTAssertTrue(isExpanded)
        binding.wrappedValue = false
        XCTAssertFalse(isExpanded)
    }

    private func finishedSession() -> AgentSession {
        AgentSession(
            id: SessionID("recent-1"),
            provider: .codex,
            harness: .codexDesktop,
            displayName: "Codex Desktop",
            state: .completed,
            updatedAt: Date().addingTimeInterval(-120),
            source: SourceProvenance(
                confidence: .exact,
                integration: .codexLocalSession,
                observedAt: Date()
            )
        )
    }

    func testExactCodexQuotaRendersAsAFullProviderRow() {
        let snapshot = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(
                    id: "codex",
                    primary: QuotaWindow(usedPercent: 56, durationMinutes: 10_080)
                )
            ],
            plan: "Pro",
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: Date()
        )
        let hostingView = NSHostingView(
            rootView: ProviderQuotaDetailRow(snapshot: snapshot, now: Date())
        )
        hostingView.frame = NSRect(x: 0, y: 0, width: 398, height: 100)
        hostingView.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(hostingView.fittingSize.height, 30)
        XCTAssertEqual(QuotaProjection.chips(from: snapshot).first?.windowLabel, "7d")
    }

    func testDetailPopoverScrollsWhenUsageRowsOverflow() {
        let viewModel = UsageViewModel(providers: [])
        viewModel.usageData = makeUsageRows(count: 36)

        let rendered = renderPopover(viewModel: viewModel)
        let scrollView = waitForScrollViewLayout(in: rendered.hostingView)

        XCTAssertNotNil(scrollView, "Expected a scroll view when usage data is present.")
        guard let scrollView else { return }

        let viewportHeight = scrollView.contentView.bounds.height
        let documentHeight = scrollView.documentView?.bounds.height ?? 0
        let viewportWidth = scrollView.contentView.bounds.width
        let documentWidth = scrollView.documentView?.bounds.width ?? 0

        XCTAssertGreaterThan(
            documentHeight,
            viewportHeight,
            "Expected overflow rows to exceed the viewport so content is scrollable."
        )
        XCTAssertGreaterThan(viewportWidth, 0, "Expected a non-zero scroll viewport width.")
        XCTAssertEqual(
            documentWidth,
            viewportWidth,
            accuracy: 2.0,
            "Expected usage rows to expand to the full scroll viewport width."
        )

        withExtendedLifetime(rendered.window) {}
    }

    func testDetailPopoverReservesSpaceOutsideScrollRegionForFooter() {
        let viewModel = UsageViewModel(providers: [])
        viewModel.usageData = makeUsageRows(count: 36)

        let rendered = renderPopover(viewModel: viewModel)
        let scrollView = waitForScrollViewLayout(in: rendered.hostingView)

        XCTAssertNotNil(scrollView, "Expected a scroll view when usage data is present.")
        guard let scrollView else { return }

        let scrollFrame = scrollView.convert(scrollView.bounds, to: rendered.hostingView)
        XCTAssertGreaterThan(scrollFrame.height, 0, "Expected a non-zero scroll region height after layout.")
        let nonScrollHeight = rendered.hostingView.bounds.height - scrollFrame.height
        XCTAssertGreaterThan(
            nonScrollHeight,
            80,
            "Expected fixed header/footer chrome to remain visible outside the scroll region."
        )

        withExtendedLifetime(rendered.window) {}
    }

    func testSortedForDisplayOrdersByHighestUsageDescending() {
        let input = [
            UsageData.mock(service: .claude, fiveHourPct: 0.20, weeklyPct: 0.40),
            UsageData.mock(service: .codex, fiveHourPct: 0.90, weeklyPct: 0.10),
            UsageData.mock(service: .gemini, fiveHourPct: 0.50, weeklyPct: 0.60)
        ]

        let sorted = DetailPopoverView.sortedForDisplay(input)

        XCTAssertEqual(sorted.map(\.service), [.codex, .gemini, .claude])
    }

    func testSortedForDisplayUsesServiceOrderAsTieBreaker() {
        let input = [
            UsageData.mock(service: .zai, fiveHourPct: 0.50, weeklyPct: 0.50),
            UsageData.mock(service: .codex, fiveHourPct: 0.50, weeklyPct: 0.50),
            UsageData.mock(service: .claude, fiveHourPct: 0.50, weeklyPct: 0.50)
        ]

        let sorted = DetailPopoverView.sortedForDisplay(input)

        XCTAssertEqual(sorted.map(\.service), [.claude, .codex, .zai])
    }

    func testSortedForDisplayKeepsUnavailableRows() {
        let unavailable = UsageData(
            service: .claude,
            fiveHourUsage: UsageMetric(used: 1, total: 100, unit: .percent, resetTime: nil),
            weeklyUsage: nil,
            lastUpdated: Date(),
            isAvailable: false
        )
        let available = UsageData.mock(service: .codex, fiveHourPct: 0.30, weeklyPct: 0.30)

        let sorted = DetailPopoverView.sortedForDisplay([unavailable, available])

        XCTAssertEqual(sorted.count, 2)
        XCTAssertTrue(sorted.contains { $0.service == .claude && !$0.isAvailable })
    }

    func testExactLiveQuotaSuppressesDuplicateLegacyProviderRow() {
        let usage = [
            UsageData.mock(service: .codex, fiveHourPct: 0.30, weeklyPct: 0.40),
            UsageData.mock(service: .claude, fiveHourPct: 0.20, weeklyPct: 0.25)
        ]
        let exactCodex = ProviderQuotaSnapshot(
            provider: .codex,
            buckets: [
                QuotaBucket(id: "codex", primary: QuotaWindow(usedPercent: 29))
            ],
            provenance: QuotaProvenance(confidence: .exact, integration: .codexAppServer),
            observedAt: Date()
        )

        let filtered = DetailPopoverView.filteredLegacyUsage(
            usage,
            authoritativeSnapshots: [exactCodex]
        )

        XCTAssertEqual(filtered.map(\.service), [.claude])
    }

    func testUnavailableLiveQuotaKeepsLegacyProviderRow() {
        let usage = [UsageData.mock(service: .codex, fiveHourPct: 0.30, weeklyPct: 0.40)]
        let unavailableCodex = ProviderQuotaSnapshot.unavailable(
            provider: .codex,
            integration: .codexAppServer,
            observedAt: Date()
        )

        let filtered = DetailPopoverView.filteredLegacyUsage(
            usage,
            authoritativeSnapshots: [unavailableCodex]
        )

        XCTAssertEqual(filtered.map(\.service), [.codex])
    }

    func testResolvedVersionStringPrefersTagOverCommitHash() {
        let version = DetailPopoverView.resolvedVersionString(from: [
            "GitVersionTag": "v1.2.3",
            "GitCommitHash": "abc1234",
            "CFBundleShortVersionString": "1.0"
        ])

        XCTAssertEqual(version, "v1.2.3")
    }

    func testResolvedVersionStringUsesCommitHashWithoutTag() {
        let version = DetailPopoverView.resolvedVersionString(from: [
            "GitVersionTag": "   ",
            "GitCommitHash": "abc1234",
            "CFBundleShortVersionString": "1.0"
        ])

        XCTAssertEqual(version, "abc1234")
    }

    func testResolvedVersionStringFallsBackToBundleVersionWhenTagAndHashMissing() {
        let version = DetailPopoverView.resolvedVersionString(from: [
            "CFBundleShortVersionString": "1.0"
        ])

        XCTAssertEqual(version, "1.0")
    }

    func testResolvedVersionStringReturnsUnknownWhenAllValuesMissing() {
        XCTAssertEqual(DetailPopoverView.resolvedVersionString(from: nil), "unknown")
        XCTAssertEqual(DetailPopoverView.resolvedVersionString(from: [:]), "unknown")
    }

    private func makeUsageRows(count: Int) -> [UsageData] {
        let services = ServiceType.allCases
        return (0..<count).map { index in
            UsageData.mock(service: services[index % services.count])
        }
    }

    private func renderPopover(
        viewModel: UsageViewModel
    ) -> (window: NSWindow, hostingView: NSHostingView<DetailPopoverView>) {
        let rootView = DetailPopoverView(viewModel: viewModel)
        let hostingView = NSHostingView(rootView: rootView)
        let frame = NSRect(
            x: 0,
            y: 0,
            width: DetailPopoverView.contentSize.width,
            height: DetailPopoverView.contentSize.height
        )
        hostingView.frame = frame

        let window = NSWindow(
            contentRect: frame,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        window.contentView = hostingView
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()

        return (window, hostingView)
    }

    private func waitForScrollViewLayout(
        in hostingView: NSView,
        timeout: TimeInterval = 1.0
    ) -> NSScrollView? {
        let deadline = Date().addingTimeInterval(timeout)
        var previousSizes: (viewport: CGSize, document: CGSize)?

        while Date() < deadline {
            hostingView.layoutSubtreeIfNeeded()

            if let scrollView = findFirstScrollView(in: hostingView),
               let documentView = scrollView.documentView {
                let viewportSize = scrollView.contentView.bounds.size
                let documentSize = documentView.bounds.size

                if viewportSize.width > 0, viewportSize.height > 0,
                   documentSize.width > 0, documentSize.height > 0 {
                    if let previousSizes,
                       abs(previousSizes.viewport.width - viewportSize.width) < 0.5,
                       abs(previousSizes.viewport.height - viewportSize.height) < 0.5,
                       abs(previousSizes.document.width - documentSize.width) < 0.5,
                       abs(previousSizes.document.height - documentSize.height) < 0.5 {
                        return scrollView
                    }
                    previousSizes = (viewportSize, documentSize)
                }
            }

            _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
        }

        XCTFail("Timed out waiting for scroll view layout to stabilize with non-zero dimensions.")
        return nil
    }

    private func findFirstScrollView(in view: NSView) -> NSScrollView? {
        if let scrollView = view as? NSScrollView {
            return scrollView
        }
        for child in view.subviews {
            if let match = findFirstScrollView(in: child) {
                return match
            }
        }
        return nil
    }

}
