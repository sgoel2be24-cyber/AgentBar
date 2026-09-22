import Foundation

/// One rendered quota window. The chip is a projection of a provider-shaped
/// snapshot, never the storage model.
struct QuotaChip: Identifiable, Hashable, Sendable {
    let id: String
    let provider: ProviderID
    let bucketName: String?
    let windowLabel: String
    let usedPercent: Int
    let amountLabel: String?
    let resetsAt: Date?
    let confidence: DataConfidence
    let provenanceDescription: String
    /// Whether this window may print `used / total` tokens, exactly or as a
    /// badged estimate, and why not when it may not. Never derived from
    /// ``usedPercent`` alone without a plan allowance behind it.
    let tokenUsage: TokenUsageDisplay
    /// What the row's value slot prints for this window, across every unit.
    let amountSlot: UsageAmountSlot

    init(
        id: String,
        provider: ProviderID,
        bucketName: String?,
        windowLabel: String,
        usedPercent: Int,
        amountLabel: String?,
        resetsAt: Date?,
        confidence: DataConfidence,
        provenanceDescription: String,
        tokenUsage: TokenUsageDisplay = .notTokenBased,
        amountSlot: UsageAmountSlot = .empty
    ) {
        self.id = id
        self.provider = provider
        self.bucketName = bucketName
        self.windowLabel = windowLabel
        self.usedPercent = usedPercent
        self.amountLabel = amountLabel
        self.resetsAt = resetsAt
        self.confidence = confidence
        self.provenanceDescription = provenanceDescription
        self.tokenUsage = tokenUsage
        self.amountSlot = amountSlot
    }

    var fraction: Double {
        min(max(Double(usedPercent) / 100, 0), 1)
    }

    /// `Codex · 5h` or, for a named bucket, `Codex · Team · 5h`.
    var title: String {
        var parts = [provider.displayName]
        if let bucketName, !bucketName.isEmpty {
            parts.append(bucketName)
        }
        parts.append(windowLabel)
        return parts.joined(separator: " · ")
    }

    /// Percentages are only shown when the provider actually reported usage.
    var valueLabel: String {
        confidence == .unavailable ? "Unavailable" : "\(usedPercent)%"
    }

    /// VoiceOver reads provider, window, usage, provenance, and reset together.
    /// An estimated pair is announced as estimated, never as a bare number.
    func accessibilityLabel(at referenceDate: Date) -> String {
        var parts = ["\(title): \(valueLabel)"]
        if let pair = tokenUsage.amountLabel {
            parts.append(tokenUsage.isEstimated ? "estimated \(pair) tokens" : "\(pair) tokens")
        } else if let amountLabel {
            parts.append(amountLabel)
        } else if let disclosure = tokenUsage.disclosure {
            parts.append(disclosure)
        }
        parts.append(confidence.displayName)
        if let resetLabel = resetLabel(at: referenceDate) {
            parts.append(resetLabel)
        }
        return parts.joined(separator: ", ")
    }

    func resetLabel(at referenceDate: Date) -> String? {
        guard let resetsAt else { return nil }
        let remaining = resetsAt.timeIntervalSince(referenceDate)
        guard remaining > 0 else { return nil }
        return "resets in \(QuotaProjection.durationString(remaining))"
    }
}

/// Adapter seam between the pre-migration `UsageData` pipeline and the
/// provider-shaped quota contracts.
///
/// Existing providers keep returning `UsageData`; it is projected into a
/// ``ProviderQuotaSnapshot`` for the new store, and projected back for the
/// existing popover rows. That keeps the shipped quota UI working while the
/// storage model migrates underneath it.
enum QuotaProjection {

    // MARK: - Legacy provider -> provider-shaped snapshot

    static let legacyBucketID = "legacy.primary"

    static func snapshot(
        from usage: UsageData,
        integration: IntegrationID = .legacyUsageProviders,
        confidence: DataConfidence? = nil
    ) -> ProviderQuotaSnapshot {
        let resolvedConfidence = confidence ?? (usage.isAvailable ? (usage.isStale ? .stale : .estimated) : .unavailable)
        let service = usage.service

        let bucket = QuotaBucket(
            id: legacyBucketID,
            displayName: nil,
            primary: usage.fiveHourUsage.total > 0 ? window(
                from: usage.fiveHourUsage,
                durationMinutes: durationMinutes(forLabel: service.fiveHourLabel),
                service: service
            ) : nil,
            secondary: usage.weeklyUsage.map {
                window(
                    from: $0,
                    durationMinutes: durationMinutes(forLabel: service.weeklyLabel),
                    service: service
                )
            }
        )

        return ProviderQuotaSnapshot(
            provider: ProviderID(service),
            buckets: usage.isAvailable ? [bucket] : [],
            plan: usage.planName,
            provenance: QuotaProvenance(confidence: resolvedConfidence, integration: integration),
            observedAt: usage.lastUpdated
        )
    }

    static func snapshots(
        from usage: [UsageData],
        integration: IntegrationID = .legacyUsageProviders
    ) -> [ProviderQuotaSnapshot] {
        usage.map { snapshot(from: $0, integration: integration) }
    }

    // MARK: - Provider-shaped snapshot -> legacy row

    /// Projects a snapshot back into the legacy row model so the shipped popover
    /// keeps rendering during migration. Returns `nil` when the snapshot cannot be
    /// represented as a legacy row (unknown provider or no usable window).
    static func usageData(from snapshot: ProviderQuotaSnapshot) -> UsageData? {
        guard let service = snapshot.provider.serviceType else { return nil }
        guard let bucket = snapshot.buckets.first, let primary = bucket.primary else {
            return nil
        }

        return UsageData(
            service: service,
            fiveHourUsage: metric(from: primary),
            weeklyUsage: bucket.secondary.map(metric(from:)),
            lastUpdated: snapshot.observedAt,
            isAvailable: snapshot.provenance.confidence != .unavailable,
            planName: snapshot.plan,
            isStale: snapshot.provenance.confidence == .stale
        )
    }

    static func usageData(from snapshots: [ProviderQuotaSnapshot]) -> [UsageData] {
        snapshots.compactMap(usageData(from:))
    }

    // MARK: - Snapshot -> UI chips

    static func chips(from snapshot: ProviderQuotaSnapshot) -> [QuotaChip] {
        guard snapshot.isAvailable else {
            return [
                QuotaChip(
                    id: "\(snapshot.provider.rawValue).unavailable",
                    provider: snapshot.provider,
                    bucketName: nil,
                    windowLabel: "Quota",
                    usedPercent: 0,
                    amountLabel: nil,
                    resetsAt: nil,
                    confidence: .unavailable,
                    provenanceDescription: snapshot.provenance.displayName
                )
            ]
        }

        return snapshot.buckets.flatMap { bucket -> [QuotaChip] in
            let windows: [(String, QuotaWindow)] = [
                bucket.primary.map { ("primary", $0) },
                bucket.secondary.map { ("secondary", $0) }
            ].compactMap { $0 }

            return windows.enumerated().map { index, entry in
                let (position, window) = entry
                let tokenUsage = TokenUsageAvailability.resolve(
                    window: window,
                    confidence: snapshot.provenance.confidence
                )
                return QuotaChip(
                    id: "\(snapshot.provider.rawValue).\(bucket.id).\(position)",
                    provider: snapshot.provider,
                    bucketName: bucket.displayName,
                    // A provider that reports no window length but does name
                    // its bucket (Antigravity meters "Gemini" and "Claude &
                    // GPT" pools with no duration) should show that name. The
                    // positional "Window 1" is the last resort, and only for a
                    // bucket that names neither.
                    windowLabel: window.durationLabel
                        ?? bucket.displayName
                        ?? "Window \(index + 1)",
                    usedPercent: window.usedPercent,
                    amountLabel: amountLabel(for: window.amount),
                    resetsAt: window.resetsAt,
                    confidence: snapshot.provenance.confidence,
                    provenanceDescription: snapshot.provenance.displayName,
                    tokenUsage: tokenUsage,
                    amountSlot: TokenUsageAvailability.amountSlot(
                        tokenUsage: tokenUsage,
                        // A window with no reported amount is a percentage
                        // window, which is exactly what the slot must disclose.
                        unit: window.amount?.unit.usageUnit ?? .percent,
                        used: window.amount?.used ?? 0,
                        total: window.amount?.total ?? 0,
                        provider: snapshot.provider
                    )
                )
            }
        }
    }

    static func chips(from snapshots: [ProviderQuotaSnapshot]) -> [QuotaChip] {
        snapshots.flatMap(chips(from:))
    }

    // MARK: - Formatting

    static func durationString(_ interval: TimeInterval) -> String {
        let totalMinutes = Int(interval) / 60
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours >= 24 {
            return "\(hours / 24)d \(hours % 24)h"
        }
        if hours > 0 {
            return "\(hours)h \(minutes)m"
        }
        return "\(max(minutes, 1))m"
    }

    static func amountLabel(for amount: QuotaAmount?) -> String? {
        guard let amount else { return nil }
        // A token figure AgentBar computed from a percentage and a plan limit is
        // never printed as a bare provider value. It reaches the UI only through
        // `tokenUsage` / `amountSlot`, which carry the visible `est.` badge.
        if amount.unit == .tokens, !amount.provenance.isProviderReported {
            return nil
        }
        // Without a provider-reported total there is no honest "x of y" to show.
        guard let total = amount.total, total > 0 else {
            return amount.unit == .percent ? nil : "\(formatted(amount.used, unit: amount.unit)) used"
        }
        if amount.unit == .percent {
            return nil
        }
        return "\(formatted(amount.used, unit: amount.unit)) / \(formatted(total, unit: amount.unit))"
    }

    private static func formatted(_ value: Double, unit: QuotaUnit) -> String {
        switch unit {
        case .dollars:
            return String(format: "$%.2f", value)
        case .tokens:
            if value >= 1_000_000 {
                return String(format: "%.1fM", value / 1_000_000)
            }
            if value >= 1_000 {
                return String(format: "%.0fK", value / 1_000)
            }
            return String(format: "%.0f", value)
        case .requests:
            return String(format: "%.0f", value)
        case .percent:
            return String(format: "%.0f%%", value)
        }
    }

    // MARK: - Window conversion

    private static func window(
        from metric: UsageMetric,
        durationMinutes: Int64?,
        service: ServiceType
    ) -> QuotaWindow {
        QuotaWindow(
            usedPercent: Int((metric.percentage * 100).rounded()),
            durationMinutes: durationMinutes,
            resetsAt: metric.resetTime,
            amount: QuotaAmount(
                used: metric.used,
                total: metric.total > 0 ? metric.total : nil,
                unit: QuotaUnit(metric.unit),
                provenance: TokenUsageAvailability.amountProvenance(
                    for: service,
                    unit: metric.unit
                )
            )
        )
    }

    private static func metric(from window: QuotaWindow) -> UsageMetric {
        guard let amount = window.amount else {
            // No provider-reported counts: represent the window as a percentage
            // rather than inventing a token total.
            return UsageMetric(
                used: Double(window.usedPercent),
                total: 100,
                unit: .percent,
                resetTime: window.resetsAt
            )
        }
        return UsageMetric(
            used: amount.used,
            total: amount.total ?? 0,
            unit: amount.unit.usageUnit,
            resetTime: window.resetsAt
        )
    }

    /// Legacy rows label windows per service; the new contract stores the window
    /// length instead, so the shipped labels map onto real durations.
    private static func durationMinutes(forLabel label: String) -> Int64? {
        switch label {
        case "5h": 300
        case "7d": 10_080
        case "1d": 1_440
        case "Mo", "MCP": 43_200
        default: nil
        }
    }
}

// MARK: - Legacy model bridging

extension ProviderID {
    init(_ service: ServiceType) {
        switch service {
        case .claude: self = .claude
        case .codex: self = .codex
        case .gemini: self = .gemini
        case .copilot: self = .copilot
        case .cursor: self = .cursor
        case .opencode: self = .opencode
        case .zai: self = .zai
        }
    }

    /// The legacy row model only knows a fixed service list; unknown providers
    /// simply do not project into it.
    var serviceType: ServiceType? {
        switch self {
        case .claude: .claude
        case .codex: .codex
        case .gemini: .gemini
        case .copilot: .copilot
        case .cursor: .cursor
        case .opencode: .opencode
        case .zai: .zai
        default: nil
        }
    }
}

extension QuotaUnit {
    init(_ unit: UsageUnit) {
        switch unit {
        case .tokens: self = .tokens
        case .requests: self = .requests
        case .dollars: self = .dollars
        case .percent: self = .percent
        }
    }

    var usageUnit: UsageUnit {
        switch self {
        case .tokens: .tokens
        case .requests: .requests
        case .dollars: .dollars
        case .percent: .percent
        }
    }
}
