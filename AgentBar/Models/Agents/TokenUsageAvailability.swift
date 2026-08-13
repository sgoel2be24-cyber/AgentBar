import Foundation

/// Why a `used tokens / total tokens` pair cannot be shown for a window.
enum TokenUsageUnavailableReason: String, Hashable, Sendable, CaseIterable {
    /// The provider reports a percentage (or rate-limit window) and no token
    /// allowance at all.
    case providerReportsPercentOnly
    /// The count exists but AgentBar derived it locally from a percentage and a
    /// configured plan limit.
    case derivedFromPlanEstimate
    /// The snapshot itself is estimated, stale, or unavailable.
    case snapshotNotExact
    /// A used count exists but neither the provider nor the configured plan
    /// states an allowance, so there is no denominator at all.
    case noReportedAllowance

    /// One short line. Everything reads the same in the UI on purpose: the user
    /// needs to know the number is not available, not why the adapter said so.
    var disclosure: String { "Token count unavailable" }

    /// The tight inline form used inside a metric row, where a full sentence
    /// would crowd out the percentage and the reset countdown.
    var compactDisclosure: String { "tokens n/a" }

    /// Longer text for the tooltip and VoiceOver, so the short form is never the
    /// only explanation the user can reach.
    var detail: String {
        switch self {
        case .providerReportsPercentOnly:
            "This provider reports percentage windows only."
        case .derivedFromPlanEstimate:
            "Only a locally derived figure exists, so no count is shown."
        case .snapshotNotExact:
            "The snapshot is estimated, stale, or unavailable."
        case .noReportedAllowance:
            "No token allowance is reported or configured for this window."
        }
    }
}

/// Why a derived `used / total` pair is still worth showing, and on what basis.
///
/// An estimated pair is only ever printed next to a visible `est.` badge, so it
/// can never be mistaken for a value the provider itself reported.
enum TokenEstimateBasis: String, Hashable, Sendable, CaseIterable {
    /// `plan allowance × the percentage the provider reported`. The percentage
    /// is authoritative; the allowance comes from the plan on the account or the
    /// plan configured in Settings.
    case configuredPlanAllowance

    var badge: String { "est." }

    var explanation: String {
        switch self {
        case .configuredPlanAllowance:
            """
            Estimated: the provider reports a percentage only. \
            The token figures are that percentage applied to the plan allowance \
            configured for this account, not a count reported by the provider.
            """
        }
    }
}

/// What a window may display for token counts.
enum TokenUsageDisplay: Hashable, Sendable {
    /// Both numbers came from the provider for this exact window.
    case exact(used: Double, total: Double)
    /// The provider reported the percentage and AgentBar applied a plan
    /// allowance to it. Printable only with a visible estimate badge.
    case estimated(used: Double, total: Double, basis: TokenEstimateBasis)
    /// The window is measured in tokens but neither an authoritative pair nor a
    /// defensible allowance exists.
    case unavailable(TokenUsageUnavailableReason)
    /// The window is not measured in tokens; no token disclosure belongs here.
    case notTokenBased

    var isExact: Bool {
        if case .exact = self { return true }
        return false
    }

    var isEstimated: Bool {
        if case .estimated = self { return true }
        return false
    }

    /// `120K / 400K` for a provider-reported pair only.
    ///
    /// Deliberately narrow: a caller that must never print a derived number can
    /// use this and cannot accidentally leak an estimate.
    var label: String? {
        guard case .exact(let used, let total) = self else { return nil }
        return TokenUsageAvailability.pairText(used, total)
    }

    /// The printable pair for either an exact or an estimated window. Callers
    /// **must** also render ``estimateBadge`` whenever it is non-`nil`.
    var amountLabel: String? {
        switch self {
        case .exact(let used, let total):
            return TokenUsageAvailability.pairText(used, total)
        case .estimated(let used, let total, _):
            return TokenUsageAvailability.pairText(used, total)
        case .unavailable, .notTokenBased:
            return nil
        }
    }

    /// Non-`nil` only for a derived pair. Its presence is what makes an estimate
    /// impossible to read as a provider value.
    var estimateBadge: String? {
        guard case .estimated(_, _, let basis) = self else { return nil }
        return basis.badge
    }

    /// The full disclosure shown instead of a fabricated pair.
    var disclosure: String? {
        guard case .unavailable(let reason) = self else { return nil }
        return reason.disclosure
    }

    /// The tight inline disclosure used inside a metric row.
    var compactDisclosure: String? {
        guard case .unavailable(let reason) = self else { return nil }
        return reason.compactDisclosure
    }

    /// Tooltip / VoiceOver text describing exactly what the numbers are.
    var explanation: String? {
        switch self {
        case .exact:
            return "Token counts reported by the provider for this window."
        case .estimated(_, _, let basis):
            return basis.explanation
        case .unavailable(let reason):
            return "\(reason.disclosure) — \(reason.detail)"
        case .notTokenBased:
            return nil
        }
    }
}

/// What the value slot of a usage row prints, for every unit rather than tokens
/// alone, so the legacy rows and the provider-shaped rows render identically.
enum UsageAmountSlot: Hashable, Sendable {
    /// A printable `used / total` pair. `isEstimated` must be surfaced visually.
    case pair(text: String, isEstimated: Bool)
    /// A compact, honest "no counts available here" disclosure.
    case unavailable(text: String)
    /// Nothing belongs in the slot.
    case empty

    var isEstimated: Bool {
        if case .pair(_, let isEstimated) = self { return isEstimated }
        return false
    }

    var text: String? {
        switch self {
        case .pair(let text, _), .unavailable(let text): return text
        case .empty: return nil
        }
    }
}

/// The single place that decides whether AgentBar may print token numbers, and
/// whether such numbers are exact or must be badged as an estimate.
///
/// Verified against the provider implementations in this repository on
/// 2026-08-10:
///
/// - **Codex** (`CodexUsageProvider`, `CodexAppServerObserver`): both the local
///   journal (`rate_limits.primary/secondary`) and `account/rateLimits/read`
///   report `used_percent`, `window_minutes`, and `resets_at`. Neither reports a
///   token allowance, so a Codex token pair is always
///   `plan allowance × used_percent`, i.e. an estimate.
/// - **Claude Code** (`ClaudeUsageProvider`): `/api/oauth/usage` returns
///   `utilization` percentages and reset timestamps only, and there is no
///   published token allowance to apply — so Claude windows carry no token pair
///   at all, estimated or otherwise.
/// - **Cursor**, **Gemini**, **Copilot**, **Z.ai**: request or percent windows;
///   none of them is token denominated.
///
/// Consequently no provider currently supplies an exact token pair. The resolver
/// below is written so that only a genuinely provider-reported amount could ever
/// turn one on, and so that a derived pair can only ever leave here labelled.
enum TokenUsageAvailability {

    /// The legacy `UsageData` pipeline has no provenance field, so this table
    /// records what each service's totals actually are. Adding a service here
    /// requires a provider that reports the allowance itself.
    static func amountProvenance(
        for service: ServiceType,
        unit: UsageUnit
    ) -> QuotaAmountProvenance {
        guard unit == .tokens else {
            // Request and percent windows are not token counts; their totals are
            // handled by the existing metric rows and are out of scope here.
            return .providerReported
        }
        switch service {
        case .codex:
            // Derived from the plan limit, never reported by Codex.
            return .planEstimate
        default:
            // No other service produces token windows today. Fail closed if one
            // ever starts to, rather than printing an unverified pair as exact.
            return .planEstimate
        }
    }

    /// Resolves one quota window. `confidence` is the snapshot's provenance.
    static func resolve(
        window: QuotaWindow,
        confidence: DataConfidence
    ) -> TokenUsageDisplay {
        guard let amount = window.amount else {
            return .notTokenBased
        }
        return resolve(amount: amount, confidence: confidence)
    }

    static func resolve(
        amount: QuotaAmount,
        confidence: DataConfidence
    ) -> TokenUsageDisplay {
        guard amount.unit == .tokens else {
            return .notTokenBased
        }
        // An unavailable snapshot has no usable numbers of any kind, so not even
        // an estimate may be derived from it.
        guard confidence != .unavailable else {
            return .unavailable(.snapshotNotExact)
        }
        guard let total = amount.total, total > 0 else {
            return .unavailable(.noReportedAllowance)
        }
        guard amount.provenance.isProviderReported else {
            return .estimated(
                used: amount.used,
                total: total,
                basis: .configuredPlanAllowance
            )
        }
        // Provider-reported numbers may only claim exactness when the snapshot
        // itself is exact.
        guard confidence == .exact else {
            return .unavailable(.snapshotNotExact)
        }
        return .exact(used: amount.used, total: total)
    }

    /// Resolves a legacy `UsageData` metric, which carries no provenance of its
    /// own and is therefore classified through ``amountProvenance(for:unit:)``.
    static func resolve(metric: UsageMetric, service: ServiceType) -> TokenUsageDisplay {
        guard metric.unit == .tokens else {
            return .notTokenBased
        }
        guard metric.total > 0 else {
            // For example the Codex `Custom` plan, which configures no allowance.
            return .unavailable(.noReportedAllowance)
        }
        let provenance = amountProvenance(for: service, unit: metric.unit)
        guard provenance.isProviderReported else {
            return .estimated(
                used: metric.used,
                total: metric.total,
                basis: .configuredPlanAllowance
            )
        }
        return .exact(used: metric.used, total: metric.total)
    }

    // MARK: - Row slots

    static let compactUnavailableText = "tokens n/a"

    /// Decides what the value slot of one usage row prints.
    ///
    /// Percent windows deliberately do not repeat their own percentage here: the
    /// truthful percentage already prints at the trailing edge of the row, so
    /// the slot carries the honest "no token counts" disclosure instead.
    /// Providers whose quota is not denominated in tokens at all.
    ///
    /// `tokens n/a` is the right disclosure for a provider that *is* token
    /// metered but reported no counts — Claude and Codex. Antigravity meters
    /// cost proportionally and has no token concept, so the same text would
    /// name a unit that was never missing; its rows show nothing instead.
    static let nonTokenDenominatedProviders: Set<ProviderID> = [.antigravity]

    static func amountSlot(
        tokenUsage: TokenUsageDisplay,
        unit: UsageUnit,
        used: Double,
        total: Double,
        provider: ProviderID? = nil
    ) -> UsageAmountSlot {
        if let provider, nonTokenDenominatedProviders.contains(provider),
           case .notTokenBased = tokenUsage {
            return .empty
        }
        switch tokenUsage {
        case .exact(let exactUsed, let exactTotal):
            return .pair(text: pairText(exactUsed, exactTotal), isEstimated: false)
        case .estimated(let estimatedUsed, let estimatedTotal, _):
            return .pair(text: pairText(estimatedUsed, estimatedTotal), isEstimated: true)
        case .unavailable(let reason):
            return .unavailable(text: reason.compactDisclosure)
        case .notTokenBased:
            switch unit {
            case .percent:
                return .unavailable(text: compactUnavailableText)
            case .requests, .dollars, .tokens:
                guard total > 0 else {
                    // Without a denominator there is no honest "x of y"; the
                    // reported count still stands on its own.
                    guard used > 0 else { return .empty }
                    return .pair(text: "\(format(used, unit: unit)) used", isEstimated: false)
                }
                return .pair(
                    text: "\(format(used, unit: unit)) / \(format(total, unit: unit))",
                    isEstimated: false
                )
            }
        }
    }

    /// Tooltip / VoiceOver text for a resolved slot.
    ///
    /// A percent window is `notTokenBased` and so carries no explanation of its
    /// own, yet its slot still discloses that there are no token counts — this
    /// makes sure that disclosure is always explained somewhere reachable.
    static func explanation(
        tokenUsage: TokenUsageDisplay,
        slot: UsageAmountSlot
    ) -> String? {
        if let explanation = tokenUsage.explanation {
            return explanation
        }
        guard case .unavailable = slot else { return nil }
        let reason = TokenUsageUnavailableReason.providerReportsPercentOnly
        return "\(reason.disclosure) — \(reason.detail)"
    }

    // MARK: - Formatting

    static func pairText(_ used: Double, _ total: Double) -> String {
        "\(format(used)) / \(format(total))"
    }

    static func format(_ value: Double) -> String {
        if value >= 1_000_000 {
            return String(format: "%.1fM", value / 1_000_000)
        }
        if value >= 1_000 {
            return String(format: "%.0fK", value / 1_000)
        }
        return String(format: "%.0f", value)
    }

    static func format(_ value: Double, unit: UsageUnit) -> String {
        switch unit {
        case .dollars: return String(format: "$%.2f", value)
        case .percent: return String(format: "%.0f%%", value)
        case .requests: return String(format: "%.0f", value)
        case .tokens: return format(value)
        }
    }
}
