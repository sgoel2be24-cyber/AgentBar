import SwiftUI

/// Top-level popover sections, in the order they are composed.
enum PopoverSection: String, Hashable, Sendable, CaseIterable {
    case activity
    case usageAndLimits
    case recentlyActive
    case footer
}

/// Which popover sections have content, and therefore where the single section
/// divider belongs.
///
/// `Usage & limits` never carries a divider above it — with no active-agent
/// content it would sit at the very top of the scroll view and separate nothing.
/// Exactly one divider sits immediately above `Recently active`, and only when
/// something is actually rendered above it, so the separator always divides two
/// real sections whether or not active-agent content is present.
struct PopoverContentPlan: Equatable, Sendable {
    let hasActivityContent: Bool
    let hasUsageContent: Bool
    let hasRecentContent: Bool

    init(
        hasActivityContent: Bool,
        hasUsageContent: Bool,
        hasRecentContent: Bool
    ) {
        self.hasActivityContent = hasActivityContent
        self.hasUsageContent = hasUsageContent
        self.hasRecentContent = hasRecentContent
    }

    var showsDividerAboveUsageAndLimits: Bool { false }

    var showsDividerAboveRecentlyActive: Bool {
        hasRecentContent && (hasActivityContent || hasUsageContent)
    }

    /// The scrollable sections that actually render, in composition order.
    var renderedSections: [PopoverSection] {
        var sections: [PopoverSection] = []
        if hasActivityContent { sections.append(.activity) }
        if hasUsageContent { sections.append(.usageAndLimits) }
        if hasRecentContent { sections.append(.recentlyActive) }
        return sections
    }
}

struct DetailPopoverView: View {
    @ObservedObject var viewModel: UsageViewModel

    /// Agent/permission/quota surface. `nil` renders the pre-migration popover
    /// unchanged, which is what a Release build without live adapters does today.
    private let agentCoordinator: AgentBarStateCoordinator?
    private let refreshCoordinator: ManualRefreshCoordinator?
    private let approvalCoordinator: CodexDesktopApprovalCoordinator?

    private var displayUsageData: [UsageData] {
        Self.sortedForDisplay(viewModel.usageData)
    }

    /// Popover width recommended by the product architecture (380–420 pt).
    static let contentSize = CGSize(width: 430, height: 570)
    static let usageLimitsStartsExpanded = true

    /// Active work first, then limits, then history, then the footer. Each
    /// section is composed exactly once.
    static let sectionOrder: [PopoverSection] = [
        .activity,
        .usageAndLimits,
        .recentlyActive,
        .footer
    ]

    init(
        viewModel: UsageViewModel,
        agentCoordinator: AgentBarStateCoordinator? = nil,
        refreshCoordinator: ManualRefreshCoordinator? = nil,
        approvalCoordinator: CodexDesktopApprovalCoordinator? = nil
    ) {
        self.viewModel = viewModel
        self.agentCoordinator = agentCoordinator
        self.refreshCoordinator = refreshCoordinator
        self.approvalCoordinator = approvalCoordinator
    }

    #if DEBUG
    /// Debug builds fall back to the fixture states so every new row can be
    /// reviewed before a live integration exists. Release builds render nothing
    /// until an adapter supplies real data.
    @MainActor
    static let fixtureAgentCoordinator = AgentBarStateCoordinator.seeded(
        with: AgentBarFixtures.state(now: Date())
    )
    #endif

    @MainActor
    private var resolvedAgentCoordinator: AgentBarStateCoordinator? {
        #if DEBUG
        agentCoordinator ?? Self.fixtureAgentCoordinator
        #else
        agentCoordinator
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if viewModel.usageData.isEmpty && resolvedAgentCoordinator == nil {
                Text("No usage data available")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 20)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if let agentCoordinator = resolvedAgentCoordinator {
                            PopoverScrollContent(
                                viewModel: viewModel,
                                sessionStore: agentCoordinator.sessionStore,
                                permissionStore: agentCoordinator.permissionStore,
                                quotaStore: agentCoordinator.quotaStore,
                                approvalCoordinator: approvalCoordinator
                            )
                        } else {
                            ForEach(displayUsageData) { data in
                                ServiceDetailRow(data: data)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // The popover is a fixed-size panel, so the scroller only ever
                // drew a line down the edge of the content while scrolling.
                .scrollIndicators(.hidden)
                .frame(maxWidth: .infinity)
            }

            Spacer(minLength: 0)

            // 4. Footer
            Divider()

            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        VStack(alignment: .leading, spacing: 2) {
                            if let error = viewModel.lastError {
                                Label(error, systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                            }
                            Label(
                                "Monitoring live · updated \(relativeTimeString())",
                                systemImage: "dot.radiowaves.left.and.right"
                            )
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        if let refreshCoordinator {
                            ManualRefreshButton(coordinator: refreshCoordinator)
                        }
                    }
                    Text(Self.versionString)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button(action: openSettings) {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Settings")
                .accessibilityLabel("Settings")
                Button("Quit") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
        }
        .padding()
        .frame(width: Self.contentSize.width, height: Self.contentSize.height)
    }

    private func openSettings() {
        PopoverController.shared.hide()
        SettingsWindowController.shared.show()
    }

    static func sortedForDisplay(_ usageData: [UsageData]) -> [UsageData] {
        let serviceOrder: [ServiceType] = [.claude, .codex, .gemini, .cursor, .opencode, .zai]
        return usageData.sorted { lhs, rhs in
            let lhsScore = max(lhs.fiveHourUsage.percentage, lhs.weeklyUsage?.percentage ?? 0)
            let rhsScore = max(rhs.fiveHourUsage.percentage, rhs.weeklyUsage?.percentage ?? 0)
            if lhsScore != rhsScore {
                return lhsScore > rhsScore
            }

            let lhsRank = serviceOrder.firstIndex(of: lhs.service) ?? serviceOrder.count
            let rhsRank = serviceOrder.firstIndex(of: rhs.service) ?? serviceOrder.count
            return lhsRank < rhsRank
        }
    }

    /// Avoid showing a second, estimated legacy row when a provider has already
    /// supplied an exact live snapshot through the agent integration layer.
    static func filteredLegacyUsage(
        _ usageData: [UsageData],
        authoritativeSnapshots: [ProviderQuotaSnapshot]
    ) -> [UsageData] {
        let exactProviders = Set(
            authoritativeSnapshots
                .filter { $0.isAvailable && $0.provenance.confidence == .exact }
                .map(\.provider)
        )
        return sortedForDisplay(usageData).filter { data in
            !exactProviders.contains(data.service.providerID)
        }
    }

    static func resolvedVersionString(from info: [String: Any]?) -> String {
        if let tag = normalizedString(info?["GitVersionTag"] as? String) {
            return tag
        }
        if let hash = normalizedString(info?["GitCommitHash"] as? String) {
            return hash
        }
        if let shortVersion = normalizedString(info?["CFBundleShortVersionString"] as? String) {
            return shortVersion
        }
        return "unknown"
    }

    private static func normalizedString(_ rawValue: String?) -> String? {
        guard let value = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static let versionString = resolvedVersionString(from: Bundle.main.infoDictionary)

    static func latestAvailableUsageDate(in usageData: [UsageData]) -> Date? {
        usageData.lazy.filter(\.isAvailable).map(\.lastUpdated).max()
    }

    private func relativeTimeString() -> String {
        guard let latest = Self.latestAvailableUsageDate(in: viewModel.usageData) else {
            return "never"
        }
        let interval = Date().timeIntervalSince(latest)
        if interval < 5 { return "just now" }
        if interval < 60 { return "\(Int(interval))s ago" }
        return "\(Int(interval / 60))m ago"
    }
}

/// Icon-only refresh control that sits with the live-monitoring status.
///
/// It occupies a fixed slot so swapping the glyph for a spinner cannot shift the
/// footer, and it never opens a login flow, a permission prompt, or a dialog.
struct ManualRefreshButton: View {
    @ObservedObject var coordinator: ManualRefreshCoordinator

    static let accessibilityLabel = "Refresh agent status and usage limits"
    static let slotSize: CGFloat = 16

    var body: some View {
        HStack(spacing: 4) {
            Button {
                Task { await coordinator.refresh() }
            } label: {
                ZStack {
                    // A fixed-size slot keeps the footer stable while the glyph
                    // is replaced by the progress indicator.
                    Color.clear
                        .frame(width: Self.slotSize, height: Self.slotSize)
                    if coordinator.isRefreshing {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(!coordinator.isRefreshControlEnabled)
            .help(Self.accessibilityLabel)
            .accessibilityLabel(Self.accessibilityLabel)
            .accessibilityValue(coordinator.isRefreshing ? "Refreshing" : "Idle")

            if let failureSummary = coordinator.lastReport?.failureSummary,
               !coordinator.isRefreshing {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                    .help(coordinator.lastReport?.failureDetail ?? failureSummary)
                    .accessibilityLabel(failureSummary)
            }
        }
    }
}

/// Composes the three scrollable sections and owns the one divider between them.
///
/// It observes the same stores the sections do, which is what lets the divider
/// decision depend on whether the sections above `Recently active` actually
/// rendered anything.
private struct PopoverScrollContent: View {
    @ObservedObject var viewModel: UsageViewModel
    @ObservedObject var sessionStore: AgentSessionStore
    @ObservedObject var permissionStore: PermissionRequestStore
    @ObservedObject var quotaStore: QuotaStore
    let approvalCoordinator: CodexDesktopApprovalCoordinator?

    private var plan: PopoverContentPlan {
        PopoverContentPlan(
            hasActivityContent: sessionStore.hermesOverview != nil || AgentSectionsView.hasContent(
                attentionSessions: sessionStore.attentionSessions.count,
                workingSessions: sessionStore.workingSessions.count,
                outstandingPermissions: permissionStore.outstanding.count,
                openSessions: sessionStore.openSessions.count
            ),
            hasUsageContent: UsageAndLimitsSection.hasContent(
                legacyRows: UsageAndLimitsSection.legacyRows(
                    usageData: viewModel.usageData,
                    snapshots: quotaStore.snapshots
                ).count,
                exactSnapshots: UsageAndLimitsSection
                    .exactSnapshots(quotaStore.snapshots).count,
                unsupportedChips: UsageAndLimitsSection.unsupportedChips(
                    chips: quotaStore.chips,
                    snapshots: quotaStore.snapshots
                ).count
            ),
            hasRecentContent: !sessionStore.recentSessions.isEmpty
        )
    }

    var body: some View {
        // 1. Active/permission content
        AgentSectionsView(
            sessionStore: sessionStore,
            permissionStore: permissionStore,
            quotaStore: quotaStore,
            approvalCoordinator: approvalCoordinator
        )
        if let hermes = sessionStore.hermesOverview {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Hermes").font(.headline)
                    Spacer()
                    Text(hermes.desktopRunning ? "Desktop open" : "Desktop closed")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let latest = hermes.latest {
                    Text(latest.modelName.isEmpty ? "Model unavailable" : latest.modelName)
                        .font(.subheadline).lineLimit(2)
                    Text(latest.usageSummary).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Text(hermes.isStale ? "Saved session · refresh unavailable" : "Latest desktop session")
                        Spacer()
                        Text(latest.updatedAt, style: .relative)
                    }.font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text(hermes.isStale ? "Session details temporarily unavailable" : "Start a chat in Hermes to see its model and token usage")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 10).fill(.regularMaterial)
            )
            .accessibilityElement(children: .combine)
        }
        // 2. Usage & limits — no divider above it; with no active-agent content
        //    it is already the first thing in the popover.
        UsageAndLimitsSection(
            viewModel: viewModel,
            quotaStore: quotaStore
        )
        // 3. Recently active, separated from Usage & limits by the one divider.
        RecentActivitySectionView(
            sessionStore: sessionStore,
            showsLeadingDivider: plan.showsDividerAboveRecentlyActive
        )
    }
}

struct UsageAndLimitsSection: View {
    @ObservedObject var viewModel: UsageViewModel
    @ObservedObject var quotaStore: QuotaStore
    @State private var isExpanded = DetailPopoverView.usageLimitsStartsExpanded

    /// Snapshots authoritative enough to replace their legacy row.
    static func exactSnapshots(
        _ snapshots: [ProviderQuotaSnapshot]
    ) -> [ProviderQuotaSnapshot] {
        snapshots.filter { $0.isAvailable && $0.provenance.confidence == .exact }
    }

    static func legacyRows(
        usageData: [UsageData],
        snapshots: [ProviderQuotaSnapshot]
    ) -> [UsageData] {
        DetailPopoverView.filteredLegacyUsage(usageData, authoritativeSnapshots: snapshots)
    }

    static func unsupportedChips(
        chips: [QuotaChip],
        snapshots: [ProviderQuotaSnapshot]
    ) -> [QuotaChip] {
        let representedProviders = Set(exactSnapshots(snapshots).map(\.provider))
        return chips.filter { !representedProviders.contains($0.provider) }
    }

    static func hasContent(
        legacyRows: Int,
        exactSnapshots: Int,
        unsupportedChips: Int
    ) -> Bool {
        legacyRows > 0 || exactSnapshots > 0 || unsupportedChips > 0
    }

    private var exactSnapshots: [ProviderQuotaSnapshot] {
        Self.exactSnapshots(quotaStore.snapshots)
    }

    private var rows: [UsageData] {
        Self.legacyRows(usageData: viewModel.usageData, snapshots: quotaStore.snapshots)
    }

    private var unsupportedChips: [QuotaChip] {
        Self.unsupportedChips(chips: quotaStore.chips, snapshots: quotaStore.snapshots)
    }

    private var hasUsageContent: Bool {
        Self.hasContent(
            legacyRows: rows.count,
            exactSnapshots: exactSnapshots.count,
            unsupportedChips: unsupportedChips.count
        )
    }

    var body: some View {
        if hasUsageContent {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "gauge.with.needle")
                        .foregroundStyle(.secondary)
                    Text("Usage & limits")
                        .font(.caption.weight(.semibold))
                    Spacer()
                    Text(summaryLabel)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(exactSnapshots) { snapshot in
                        ProviderQuotaDetailRow(snapshot: snapshot, now: Date())
                    }
                    if !unsupportedChips.isEmpty {
                        QuotaChipStrip(chips: unsupportedChips, now: Date())
                    }
                    ForEach(rows) { data in
                        ServiceDetailRow(data: data)
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    private var summaryLabel: String {
        let exactPeak = exactSnapshots.map { $0.peakFraction * 100 }.max()
        let legacyPeak = rows.filter(\.isAvailable).map {
            max($0.fiveHourUsage.percentage, $0.weeklyUsage?.percentage ?? 0) * 100
        }.max()
        if let peak = [exactPeak, legacyPeak].compactMap({ $0 }).max() {
            return "peak \(Int(peak.rounded()))%"
        }
        let count = Set(quotaStore.chips.map(\.provider) + rows.map { ProviderID($0.service) }).count
        return "\(count) \(count == 1 ? "provider" : "providers")"
    }
}

/// Exact provider quota rendered in the same visual language as legacy Claude
/// and Cursor rows: provider dot, plan, compact bar, then one line per window.
struct ProviderQuotaDetailRow: View {
    let snapshot: ProviderQuotaSnapshot
    let now: Date

    private var chips: [QuotaChip] {
        QuotaProjection.chips(from: snapshot)
    }

    private var service: ServiceType? {
        snapshot.provider.serviceType
    }

    /// The provider's branded colour, falling back to the legacy per-service
    /// palette and only then to the accent.
    ///
    /// Antigravity has no `ServiceType`, so without this it rendered in the
    /// accent blue — indistinguishable from Cursor — while its card and
    /// menu-bar pulse were green.
    private var providerColor: Color {
        ProviderVisualIdentity.statusItemTint(for: snapshot.provider)
            ?? service?.darkColor
            ?? .accentColor
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle()
                    .fill(providerColor)
                    .frame(width: 8, height: 8)
                Text(snapshot.provider.displayName)
                    .font(.subheadline.weight(.medium))
                if let plan = snapshot.plan {
                    Text(plan)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Color.gray.opacity(0.2))
                        RoundedRectangle(cornerRadius: 2)
                            .fill(providerColor)
                            .frame(width: geometry.size.width * snapshot.peakFraction)
                    }
                }
                .frame(width: 60, height: 8)
            }

            ForEach(chips) { chip in
                ProviderQuotaMetricRow(chip: chip, now: now)
            }
        }
        .padding(.vertical, 4)
        .help(tooltip)
    }

    /// Explains the provenance once per provider row, says on what basis any
    /// token figures in the rows below were produced, and discloses any window
    /// whose reported percentage disagrees with its reported counts.
    private var tooltip: String {
        var parts = [snapshot.provenance.displayName]
        let explanations = chips.compactMap(\.tokenUsage.explanation)
        if let first = explanations.first {
            parts.append(first)
        }
        if let mismatch = Self.percentMismatchDisclosure(for: snapshot) {
            parts.append(mismatch)
        }
        return parts.joined(separator: "\n")
    }

    /// A provider can report a percentage that is not `used / total` — Cursor
    /// does. Saying so is better than letting the row look like bad arithmetic.
    static func percentMismatchDisclosure(for snapshot: ProviderQuotaSnapshot) -> String? {
        for window in snapshot.buckets.flatMap(\.windows) {
            guard let amount = window.amount,
                  let total = amount.total,
                  amount.provenance.isProviderReported else { continue }
            if let explanation = CursorQuotaMapper.percentExplanation(
                reported: Double(window.usedPercent),
                used: amount.used,
                limit: total
            ) {
                return explanation
            }
        }
        return nil
    }
}

private struct ProviderQuotaMetricRow: View {
    let chip: QuotaChip
    let now: Date

    var body: some View {
        HStack {
            // 30pt fits `5h`/`7d`, which is all this column ever held until a
            // provider started naming its windows — `Gemini` and `Claude & GPT`
            // wrapped to two and three lines inside it. The width is now a
            // floor rather than a cap, so the short duration labels still line
            // up across rows while a named pool gets the room it needs on one
            // line.
            Text(chip.windowLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .frame(minWidth: 30, alignment: .leading)
            // The truthful percentage always prints at the trailing edge; this
            // slot carries the counts, or an honest note that there are none.
            UsageAmountSlotView(
                slot: chip.amountSlot,
                explanation: TokenUsageAvailability.explanation(
                    tokenUsage: chip.tokenUsage,
                    slot: chip.amountSlot
                )
            )
            Spacer()
            if let reset = chip.resetLabel(at: now) {
                Text(reset.replacingOccurrences(of: "resets in ", with: ""))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 8))
                    .foregroundStyle(.secondary)
            }
            Text(chip.valueLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(chip.fraction > 0.8 ? .red : .primary)
                .frame(width: 30, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(chip.accessibilityLabel(at: now))
    }
}

private extension ServiceType {
    var providerID: ProviderID {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        case .copilot: .copilot
        case .cursor: .cursor
        case .opencode: .opencode
        case .zai: .zai
        }
    }
}

struct ServiceDetailRow: View {
    let data: UsageData

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle()
                    .fill(data.service.darkColor)
                    .frame(width: 8, height: 8)
                Text(data.service.rawValue)
                    .font(.subheadline.weight(.medium))
                if let planName = data.planName {
                    Text(planName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if data.isStale {
                    Text("Stale")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .help("Last known usage; the latest refresh did not return current values.")
                }
                Spacer()
                if data.isAvailable {
                    MiniBarView(data: data)
                        .frame(width: 60, height: 8)
                } else {
                    Text("Unavailable")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            if data.isAvailable {
                if data.fiveHourUsage.total > 0 {
                    MetricRow(
                        label: data.service.fiveHourLabel,
                        metric: data.fiveHourUsage,
                        service: data.service
                    )
                } else {
                    Text("\(data.service.fiveHourLabel) usage unavailable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let weekly = data.weeklyUsage {
                    MetricRow(
                        label: data.service.weeklyLabel,
                        metric: weekly,
                        service: data.service
                    )
                }
            }
        }
        .padding(.vertical, 4)
    }
}

/// The value slot of a usage row.
///
/// An estimated pair always carries the visible `est.` badge, so a figure
/// AgentBar derived from a plan allowance can never be read as a number the
/// provider reported.
struct UsageAmountSlotView: View {
    let slot: UsageAmountSlot
    var explanation: String?

    /// Keeps the counts, the reset countdown, and the percentage on a stable
    /// grid across providers with different unit shapes.
    static let minimumWidth: CGFloat = 96

    var body: some View {
        content
            .frame(minWidth: Self.minimumWidth, alignment: .leading)
            .help(explanation ?? "")
            .accessibilityLabel(Self.accessibilityLabel(for: slot))
    }

    nonisolated static func accessibilityLabel(for slot: UsageAmountSlot) -> String {
        switch slot {
        case .pair(let text, let isEstimated):
            return isEstimated ? "estimated \(text)" : text
        case .unavailable(let text):
            return text
        case .empty:
            return ""
        }
    }

    @ViewBuilder
    private var content: some View {
        switch slot {
        case .pair(let text, let isEstimated):
            HStack(spacing: 4) {
                if isEstimated {
                    Text(TokenEstimateBasis.configuredPlanAllowance.badge)
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 1)
                        .background(
                            .secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 3)
                        )
                }
                Text(text)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(isEstimated ? .secondary : .primary)
                    .lineLimit(1)
            }
        case .unavailable(let text):
            Text(text)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        case .empty:
            EmptyView()
        }
    }
}

struct MetricRow: View {
    let label: String
    let metric: UsageMetric
    /// Used to decide whether a token pair is source-backed for this window.
    var service: ServiceType?

    /// Token windows print `used / total` exactly when the provider reported
    /// both numbers, as a badged estimate when only a plan allowance backs the
    /// denominator, and as a compact disclosure when neither exists.
    private var tokenUsage: TokenUsageDisplay {
        guard let service else { return .notTokenBased }
        return TokenUsageAvailability.resolve(metric: metric, service: service)
    }

    private var slot: UsageAmountSlot {
        TokenUsageAvailability.amountSlot(
            tokenUsage: tokenUsage,
            unit: metric.unit,
            used: metric.used,
            total: metric.total
        )
    }

    var body: some View {
        HStack {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            UsageAmountSlotView(
                slot: slot,
                explanation: TokenUsageAvailability.explanation(
                    tokenUsage: tokenUsage,
                    slot: slot
                )
            )
            Spacer()
            if let reset = metric.resetTime {
                let remaining = reset.timeIntervalSinceNow
                if remaining > 0 {
                    Text(formatDuration(remaining))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 8))
                        .foregroundStyle(.secondary)
                }
            }
            Text("\(Int(metric.percentage * 100))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(metric.percentage > 0.8 ? .red : .primary)
                .frame(width: 30, alignment: .trailing)
        }
    }

    private func formatDuration(_ interval: TimeInterval) -> String {
        let totalMinutes = Int(interval) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours >= 24 {
            let days = hours / 24
            let remainHours = hours % 24
            return "\(days)d \(remainHours)h"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(minutes)m"
    }
}

struct MiniBarView: View {
    let data: UsageData

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.gray.opacity(0.2))
                if let weekly = data.weeklyUsage, weekly.percentage > 0 {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(data.service.lightColor)
                        .frame(width: geo.size.width * weekly.percentage)
                }
                RoundedRectangle(cornerRadius: 2)
                    .fill(data.service.darkColor)
                    .frame(width: geo.size.width * data.fiveHourUsage.percentage)
            }
        }
    }
}
