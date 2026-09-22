import SwiftUI

/// Active part of the popover: the activity summary, anything needing a human,
/// and everything currently working.
///
/// `Recently active` deliberately lives in ``RecentActivitySectionView`` instead,
/// because the popover renders it *after* `Usage & limits`. Keeping the two in
/// separate views is what guarantees the recent list is composed exactly once.
///
/// Every subview is a pure projection of the stores, so each state can be rendered
/// from fixtures before any live adapter exists.
struct AgentSectionsView: View {
    @ObservedObject var sessionStore: AgentSessionStore
    @ObservedObject var permissionStore: PermissionRequestStore
    @ObservedObject var quotaStore: QuotaStore

    /// Optional Codex Desktop approval bridge. `nil` keeps every attention card
    /// strictly informational, which is also the behaviour when Accessibility is
    /// disabled.
    private let approvalCoordinator: CodexDesktopApprovalCoordinator?

    /// Injected by tests and previews; `nil` follows the clock so countdowns are real.
    private let fixedNow: Date?
    @State private var tickNow = Date()

    init(
        sessionStore: AgentSessionStore,
        permissionStore: PermissionRequestStore,
        quotaStore: QuotaStore,
        approvalCoordinator: CodexDesktopApprovalCoordinator? = nil,
        now: Date? = nil
    ) {
        self.sessionStore = sessionStore
        self.permissionStore = permissionStore
        self.quotaStore = quotaStore
        self.approvalCoordinator = approvalCoordinator
        self.fixedNow = now
    }

    private var now: Date { fixedNow ?? tickNow }

    /// Whether the active section renders anything at all. Exposed because the
    /// popover's divider placement depends on it.
    static func hasContent(
        attentionSessions: Int,
        workingSessions: Int,
        outstandingPermissions: Int,
        openSessions: Int = 0
    ) -> Bool {
        attentionSessions > 0 || workingSessions > 0 || outstandingPermissions > 0 || openSessions > 0
    }

    private var hasContent: Bool {
        Self.hasContent(
            attentionSessions: sessionStore.attentionSessions.count,
            workingSessions: sessionStore.workingSessions.count,
            outstandingPermissions: permissionStore.outstanding.count,
            openSessions: sessionStore.openSessions.count
        )
    }

    private var hasActiveWork: Bool {
        Self.shouldShowActivitySummary(
            workingSessions: sessionStore.workingSessions.count,
            attentionSessions: sessionStore.attentionSessions.count,
            pendingPermissions: permissionStore.pending.count
        )
    }

    static func shouldShowActivitySummary(
        workingSessions: Int,
        attentionSessions: Int,
        pendingPermissions: Int
    ) -> Bool {
        workingSessions > 0 || attentionSessions > 0 || pendingPermissions > 0
    }

    var body: some View {
        if hasContent {
            VStack(alignment: .leading, spacing: 14) {
                if hasActiveWork {
                    AgentSummaryHeader(summary: sessionStore.summary)
                }

                if !permissionStore.pending.isEmpty || !sessionStore.attentionSessions.isEmpty {
                    AgentSectionHeader(title: "Needs attention", systemImage: "exclamationmark.shield")
                    ForEach(permissionStore.pending) { request in
                        PermissionRequestCard(request: request, now: now) { decision in
                            permissionStore.decide(request.id, decision)
                        }
                    }
                    ForEach(sessionStore.attentionSessions) { session in
                        attentionCard(for: session)
                    }
                }

                if !permissionStore.awaitingProvider.isEmpty {
                    AgentSectionHeader(title: "Awaiting provider", systemImage: "hourglass")
                    ForEach(permissionStore.awaitingProvider) { request in
                        PermissionRequestCard(request: request, now: now) { _ in }
                    }
                }

                if !sessionStore.openSessions.isEmpty {
                    AgentSectionHeader(title: "Open sessions", systemImage: "terminal")
                    ForEach(sessionStore.openSessions) { session in
                        LiveAgentCard(session: session, now: now)
                    }
                }

                if !sessionStore.workingSessions.isEmpty {
                    AgentSectionHeader(title: "Working now", systemImage: "waveform.path.ecg")
                    ForEach(sessionStore.workingSessions) { session in
                        LiveAgentCard(session: session, now: now)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { date in
                if fixedNow == nil {
                    tickNow = date
                }
                refreshApprovalAvailabilityIfNeeded()
            }
            .onAppear { refreshApprovalAvailabilityIfNeeded() }
            .onChange(of: sessionStore.attentionSessions) {
                refreshApprovalAvailabilityIfNeeded()
            }
        }
    }

    @ViewBuilder
    private func attentionCard(for session: AgentSession) -> some View {
        if let approvalCoordinator,
           !CodexApprovalResolver.waitingCodexDesktopSessions([session]).isEmpty {
            CodexDesktopApprovalCard(
                coordinator: approvalCoordinator,
                session: session,
                sessions: sessionStore.attentionSessions,
                now: now
            )
        } else {
            LiveAgentCard(session: session, now: now)
        }
    }

    /// Only touches Accessibility when a Codex Desktop session is actually
    /// waiting, so the ordinary case performs no AX reads at all.
    private func refreshApprovalAvailabilityIfNeeded() {
        guard let approvalCoordinator else { return }
        guard !CodexApprovalResolver
            .waitingCodexDesktopSessions(sessionStore.attentionSessions)
            .isEmpty else { return }
        approvalCoordinator.refreshAvailability(sessions: sessionStore.attentionSessions)
    }
}

/// `Recently active`, rendered after `Usage & limits`.
///
/// The header row itself is the disclosure control: there is no trailing
/// "Show all"/"Show less" text, and collapsing or expanding is a single click,
/// Return, or Space on the row.
///
/// It also owns the popover's single section divider. The divider belongs here
/// rather than above `Usage & limits`, where it would separate nothing whenever
/// there is no active-agent content above it.
struct RecentActivitySectionView: View {
    @ObservedObject var sessionStore: AgentSessionStore

    /// Number of chats shown once the section is collapsed.
    static let collapsedLimit = 3

    /// Recent chats are the reason the section exists, so the popover opens on
    /// the full list. Clicking the header collapses it to the short subset,
    /// which is the inverse of the usual disclosure default and deliberate.
    static let startsExpanded = true

    /// Decided by ``PopoverContentPlan`` so the rule stays in one place.
    private let showsLeadingDivider: Bool

    private let fixedNow: Date?
    @State private var tickNow = Date()
    @State private var isExpanded = RecentActivitySectionView.startsExpanded

    init(
        sessionStore: AgentSessionStore,
        showsLeadingDivider: Bool = false,
        now: Date? = nil
    ) {
        self.sessionStore = sessionStore
        self.showsLeadingDivider = showsLeadingDivider
        self.fixedNow = now
    }

    private var now: Date { fixedNow ?? tickNow }

    /// Collapsed shows the short subset; expanded shows every recent chat.
    static func visibleCount(total: Int, isExpanded: Bool) -> Int {
        isExpanded ? total : min(total, collapsedLimit)
    }

    private var visibleSessions: ArraySlice<AgentSession> {
        sessionStore.recentSessions.prefix(
            Self.visibleCount(
                total: sessionStore.recentSessions.count,
                isExpanded: isExpanded
            )
        )
    }

    var body: some View {
        if !sessionStore.recentSessions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                if showsLeadingDivider {
                    Divider()
                        .padding(.bottom, 2)
                        .accessibilityHidden(true)
                }
                RecentSectionHeader(
                    count: sessionStore.recentSessions.count,
                    isExpanded: $isExpanded
                )
                ForEach(visibleSessions) { session in
                    RecentSessionRow(session: session, now: now)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { date in
                if fixedNow == nil {
                    tickNow = date
                }
            }
        }
    }
}

// MARK: - Headers

struct AgentSummaryHeader: View {
    let summary: AgentActivitySummary

    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.16))
                    .frame(width: 30, height: 30)
                Image(systemName: statusSymbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(statusColor)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(summary.needsAttention > 0 ? "Action needed" : summary.working > 0 ? "Agents are working" : "Agent monitor")
                    .font(.subheadline.weight(.semibold))
                Text(summary.headline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if summary.working > 0 {
                Text("LIVE")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.green.opacity(0.12), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Agent activity: \(summary.headline)")
    }

    private var statusColor: Color {
        if summary.needsAttention > 0 { return .orange }
        if summary.working > 0 { return .green }
        return .secondary
    }

    private var statusSymbol: String {
        if summary.needsAttention > 0 { return "exclamationmark.shield.fill" }
        if summary.working > 0 { return "waveform.path.ecg" }
        return "sparkles"
    }
}

struct AgentSectionHeader: View {
    let title: String
    let systemImage: String

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The whole header row is the expand/collapse control. It keeps a chevron and
/// the chat count and drops the separate "Show all"/"Show less" affordance.
struct RecentSectionHeader: View {
    let count: Int
    @Binding var isExpanded: Bool

    static func accessibilityLabel(count: Int) -> String {
        "Recently active, \(count) \(count == 1 ? "chat" : "chats")"
    }

    static func accessibilityValue(isExpanded: Bool) -> String {
        isExpanded ? "Expanded" : "Collapsed"
    }

    static func accessibilityActionName(isExpanded: Bool) -> String {
        isExpanded ? "Collapse recent chats" : "Show all recent chats"
    }

    var body: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 10))
                Text("Recently active")
                    .font(.caption.weight(.semibold))
                Text("\(count)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.secondary.opacity(0.12), in: Capsule())
                Spacer()
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Self.accessibilityActionName(isExpanded: isExpanded))
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityLabel(Self.accessibilityLabel(count: count))
        .accessibilityValue(Self.accessibilityValue(isExpanded: isExpanded))
        .accessibilityHint(Self.accessibilityActionName(isExpanded: isExpanded))
    }
}

// MARK: - Session rows

struct LiveAgentCard: View {
    let session: AgentSession
    let now: Date
    /// Optional Codex Desktop approval affordance. `nil` renders the card exactly
    /// as before: informational only.
    var approvalFooter: AnyView?

    /// Provider identity while working; semantic urgency colours otherwise.
    private var theme: ProviderCardTheme {
        ProviderCardTheme.resolve(provider: session.provider, state: session.state)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProviderAvatarView(provider: session.provider)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.projectName ?? session.displayName)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if (session.projectName ?? session.displayName) != session.harness.displayName {
                        Text(session.harness.displayName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                stateBadge
            }

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(session.model?.displayName ?? "Model unavailable")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                    .foregroundStyle(session.model == nil ? .secondary : .primary)
                    .lineLimit(1)
                if let effort = session.model?.reasoningEffortOrVariant {
                    Text(effort.uppercased())
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.secondary.opacity(0.10), in: Capsule())
                }
                Spacer()
                if let elapsed = session.elapsed(at: now) {
                    Text(QuotaProjection.durationString(elapsed))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }

            if let workingDirectory = session.workingDirectory?.path {
                Label {
                    Text(workingDirectory)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder")
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .help(workingDirectory)
                .accessibilityLabel("Working in \(workingDirectory)")
            }

            HStack(spacing: 6) {
                if session.state.isWorking {
                    ProgressView()
                        .controlSize(.mini)
                        .scaleEffect(0.75)
                        .frame(width: 12, height: 12)
                        .tint(theme.accent)
                } else {
                    Image(systemName: session.stateSymbolName)
                        .font(.system(size: 9))
                        .foregroundStyle(AgentStateStyle.color(for: session.state))
                        .frame(width: 12)
                }
                Text(session.currentActivity ?? session.stateLabel)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }

            if let approvalFooter {
                Divider().opacity(0.4)
                approvalFooter
            }
        }
        .padding(11)
        .background(
            RoundedRectangle(cornerRadius: 11)
                .fill(.regularMaterial)
                .overlay(
                    RoundedRectangle(cornerRadius: 11)
                        .fill(theme.fill)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11)
                .strokeBorder(theme.border, lineWidth: 1)
        )
        .help(tooltip)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    /// The state chip follows provider identity while an agent is progressing on
    /// its own, and the semantic attention colour the moment it is not.
    private var stateBadge: some View {
        Label(session.stateLabel, systemImage: session.stateSymbolName)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(theme.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(theme.accent.opacity(0.12), in: Capsule())
    }

    private var tooltip: String {
        var parts = [session.stateLabel, session.harnessModelLabel]
        if let identifier = session.model?.identifier { parts.append("Model id: \(identifier)") }
        parts.append("Source: \(session.source.displayName)")
        return parts.joined(separator: "\n")
    }

    private var accessibilityLabel: String {
        [session.displayName, session.stateLabel, session.harnessModelLabel, session.currentActivity]
            .compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// A waiting Codex Desktop card that can optionally drive the native approval
/// control through the opt-in Accessibility bridge.
///
/// The buttons only appear when the coordinator has verified a single waiting
/// session against one unambiguous, enabled control pair inside the verified
/// Codex process. Everything else renders a short status that never claims
/// AgentBar can approve.
struct CodexDesktopApprovalCard: View {
    @ObservedObject var coordinator: CodexDesktopApprovalCoordinator
    let session: AgentSession
    let sessions: [AgentSession]
    let now: Date

    var body: some View {
        LiveAgentCard(
            session: session,
            now: now,
            approvalFooter: AnyView(footer)
        )
    }

    @ViewBuilder
    private var footer: some View {
        switch coordinator.uiState(for: session) {
        case .actionable:
            HStack(spacing: 6) {
                Text("Approve in Codex Desktop")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                ForEach(PermissionDecision.userFacing, id: \.self) { decision in
                    Button(decision.displayName) {
                        coordinator.send(decision, for: session, sessions: sessions)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(decision == .deny ? .secondary : .orange)
                    .accessibilityLabel("\(decision.displayName) in Codex Desktop")
                }
            }
        case .awaitingCodex:
            Label(
                "Sent to Codex Desktop · waiting for Codex to confirm",
                systemImage: "hourglass"
            )
            .font(.system(size: 9))
            .foregroundStyle(.secondary)
            .lineLimit(2)
        case .status(let message):
            Text(message)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
        }
    }
}

struct AgentSessionRow: View {
    let session: AgentSession
    let now: Date

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: session.stateSymbolName)
                .font(.system(size: 10))
                .foregroundStyle(AgentStateStyle.color(for: session.state))
                .frame(width: 12)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if session.isSubagent {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                    }
                    Text(session.displayName)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if let elapsed = session.elapsed(at: now) {
                        Text(QuotaProjection.durationString(elapsed))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }

                Text(secondaryLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let activity = session.currentActivity {
                    Text(activity)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
        .help(tooltip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
    }

    /// `Codex · gpt-5.6 · xhigh — AgentBar`, degrading when the harness reports
    /// no model or no reasoning effort.
    private var secondaryLine: String {
        var line = session.harnessModelLabel
        if let project = session.projectName {
            line += " — \(project)"
        }
        if !session.source.confidence.isAuthoritative {
            line += " (\(session.source.confidence.displayName.lowercased()))"
        }
        return line
    }

    private var tooltip: String {
        var parts = [session.stateLabel, session.harnessModelLabel]
        if let identifier = session.model?.identifier {
            parts.append("Model id: \(identifier)")
        }
        if let provenance = session.model?.provenance {
            parts.append("Model source: \(provenance.displayName)")
        }
        parts.append("Session source: \(session.source.displayName)")
        return parts.joined(separator: "\n")
    }

    private var accessibilityLabel: String {
        var parts = [session.displayName, session.stateLabel, session.harnessModelLabel]
        if let project = session.projectName {
            parts.append("project \(project)")
        }
        if let activity = session.currentActivity {
            parts.append(activity)
        }
        return parts.joined(separator: ", ")
    }
}

struct RecentSessionRow: View {
    let session: AgentSession
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: session.stateSymbolName)
                .font(.system(size: 9))
                .foregroundStyle(AgentStateStyle.color(for: session.state))
                .frame(width: 12)

            Text(session.displayName)
                .font(.caption2)
                .lineLimit(1)
                .truncationMode(.middle)

            Text(session.harnessModelLabel)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Text(relativeLabel)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "\(session.displayName), \(session.stateLabel), \(session.harnessModelLabel), \(relativeLabel)"
        )
    }

    private var relativeLabel: String {
        let interval = now.timeIntervalSince(session.updatedAt)
        guard interval > 0 else { return "just now" }
        return "\(QuotaProjection.durationString(interval)) ago"
    }
}

enum AgentStateStyle {
    static func color(for state: AgentState) -> Color {
        switch state {
        case .waitingPermission: .orange
        case .waitingInput: .yellow
        case .failed: .red
        case .usageLimited, .budgetLimited: .purple
        case .disconnected: .gray
        case .paused: .gray
        case .working, .autoApproving: .accentColor
        case .completed: .green
        case .inactive: .secondary
        }
    }
}

// MARK: - Permission card

struct PermissionRequestCard: View {
    let request: PermissionRequest
    let now: Date
    let onDecision: (PermissionDecision) -> Void

    @State private var isDetailExpanded = false
    @State private var isConfirmingAllow = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: request.kind.symbolName)
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                Text(request.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(2)
                Spacer(minLength: 4)
                statusBadge
            }

            Text(request.summary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)

            Text(attributionLine)
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)

            HStack(spacing: 4) {
                riskBadge
                if request.requiresSecondConfirmation {
                    Label("Broad scope", systemImage: "exclamationmark.triangle")
                        .font(.system(size: 9))
                        .foregroundStyle(.orange)
                }
            }

            if request.workingDirectory != nil || request.displayedRisk.rationale != nil {
                DisclosureGroup(isExpanded: $isDetailExpanded) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let directory = request.workingDirectory {
                            Text(directory.path)
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        if let rationale = request.displayedRisk.rationale {
                            Text("\(rationale) — \(request.displayedRisk.provenance.displayName)")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } label: {
                    Text("Details")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
            }

            if request.status == .pending {
                pendingFooter
            } else {
                resolvedFooter
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.orange.opacity(request.status == .pending ? 0.10 : 0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    Color.orange.opacity(request.isUrgent(at: now) ? 0.65 : 0.25),
                    lineWidth: request.isUrgent(at: now) ? 1.5 : 1
                )
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
    }

    private var attributionLine: String {
        var parts = [request.harness.displayName]
        if let model = request.model {
            parts.append(model.compactLabel)
        } else {
            parts.append("Model unavailable")
        }
        if let project = request.projectName {
            parts.append(project)
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var statusBadge: some View {
        if request.status == .pending {
            Text(countdownLabel)
                .font(.caption2.monospacedDigit().weight(request.isUrgent(at: now) ? .bold : .regular))
                .foregroundStyle(request.isUrgent(at: now) ? .orange : .secondary)
        } else {
            Text(request.status.displayName)
                .font(.system(size: 9))
                .foregroundStyle(.secondary)
        }
    }

    private var riskBadge: some View {
        Label(request.displayedRisk.level.displayName, systemImage: riskSymbol)
            .font(.system(size: 9))
            .foregroundStyle(riskColor)
    }

    private var riskSymbol: String {
        switch request.displayedRisk.level {
        case .high: "exclamationmark.octagon"
        case .moderate: "exclamationmark.circle"
        case .low: "checkmark.shield"
        case .unrated: "questionmark.circle"
        }
    }

    private var riskColor: Color {
        switch request.displayedRisk.level {
        case .high: .red
        case .moderate: .orange
        case .low: .green
        case .unrated: .secondary
        }
    }

    /// The real remaining time against the configured hook deadline.
    private var countdownLabel: String {
        let remaining = request.remainingTime(at: now)
        guard remaining > 0 else { return "expired" }
        if remaining < 60 {
            return "\(Int(remaining))s"
        }
        return QuotaProjection.durationString(remaining)
    }

    @ViewBuilder
    private var pendingFooter: some View {
        if isConfirmingAllow {
            VStack(alignment: .leading, spacing: 4) {
                Text("Allow this once? It is outside the workspace or rated high risk.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Button("Cancel") { isConfirmingAllow = false }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Button("Confirm Allow Once") { onDecision(.allowOnce) }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
        } else {
            HStack(spacing: 6) {
                Text(request.interactionMode.noDecisionOutcomeDescription)
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
                Spacer(minLength: 4)
                ForEach(request.userFacingDecisions, id: \.self) { decision in
                    Button(decision.displayName) {
                        if decision == .allowOnce && request.requiresSecondConfirmation {
                            isConfirmingAllow = true
                        } else {
                            onDecision(decision)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(decision == .deny ? .secondary : .orange)
                }
            }
        }
    }

    @ViewBuilder
    private var resolvedFooter: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let resolution = request.resolution {
                Text(resolutionLine(resolution))
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
                if let note = resolution.note {
                    Text(note)
                        .font(.system(size: 9))
                        .foregroundStyle(.tertiary)
                        .lineLimit(2)
                }
            }
        }
    }

    private func resolutionLine(_ resolution: DecisionResolution) -> String {
        switch resolution.decision {
        case .abstain:
            return "AgentBar made no decision · \(request.status.displayName)"
        case .allowOnce, .deny:
            return "\(resolution.decision.displayName) sent · \(request.status.displayName)"
        }
    }

    private var accessibilityLabel: String {
        var parts = [request.title, request.summary, attributionLine, request.displayedRisk.level.displayName]
        if request.status == .pending {
            parts.append("\(countdownLabel) remaining")
        } else {
            parts.append(request.status.displayName)
        }
        return parts.joined(separator: ", ")
    }

    #if DEBUG
    func triggerDecisionForTesting(_ decision: PermissionDecision) {
        onDecision(decision)
    }
    #endif
}

// MARK: - Quota chips

struct QuotaChipStrip: View {
    let chips: [QuotaChip]
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(chips) { chip in
                QuotaChipView(chip: chip, now: now)
            }
        }
    }
}

struct QuotaChipView: View {
    let chip: QuotaChip
    let now: Date

    var body: some View {
        HStack(spacing: 6) {
            Text(chip.title)
                .font(.caption2)
                .lineLimit(1)

            if chip.confidence == .unavailable {
                Text(chip.valueLabel)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.gray.opacity(0.2))
                        Capsule()
                            .fill(barColor)
                            .frame(width: geo.size.width * chip.fraction)
                    }
                }
                .frame(height: 5)

                Text(chip.valueLabel)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(chip.fraction > 0.8 ? .red : .primary)
            }

            if !chip.confidence.isAuthoritative {
                Image(systemName: "info.circle")
                    .font(.system(size: 8))
                    .foregroundStyle(.tertiary)
            }
        }
        .help(tooltip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(chip.accessibilityLabel(at: now))
    }

    private var barColor: Color {
        chip.confidence.isAuthoritative ? .accentColor : .secondary
    }

    private var tooltip: String {
        var parts = [chip.provenanceDescription]
        if let amountLabel = chip.amountLabel {
            parts.append(amountLabel)
        }
        if let resetLabel = chip.resetLabel(at: now) {
            parts.append(resetLabel)
        }
        return parts.joined(separator: "\n")
    }
}

// MARK: - Previews

#if DEBUG
@MainActor
private func fixtureCoordinator() -> AgentBarStateCoordinator {
    AgentBarStateCoordinator.seeded(with: AgentBarFixtures.state())
}

#Preview("Agent sections — all fixture states") {
    let coordinator = fixtureCoordinator()
    return AgentSectionsView(
        sessionStore: coordinator.sessionStore,
        permissionStore: coordinator.permissionStore,
        quotaStore: coordinator.quotaStore,
        now: AgentBarFixtures.referenceDate
    )
    .padding()
    .frame(width: 400)
}

#Preview("Permission card — high risk, urgent") {
    PermissionRequestCard(
        request: AgentBarFixtures.requests()[0],
        now: AgentBarFixtures.referenceDate,
        onDecision: { _ in }
    )
    .padding()
    .frame(width: 384)
}

#Preview("Permission card — expired, headless") {
    PermissionRequestCard(
        request: AgentBarFixtures.requests()[3],
        now: AgentBarFixtures.referenceDate,
        onDecision: { _ in }
    )
    .padding()
    .frame(width: 384)
}

#Preview("Quota chips") {
    QuotaChipStrip(
        chips: QuotaProjection.chips(from: AgentBarFixtures.quotaSnapshots()),
        now: AgentBarFixtures.referenceDate
    )
    .padding()
    .frame(width: 384)
}
#endif
