import Foundation

enum QuotaUnit: String, Hashable, Sendable, Codable, CaseIterable {
    case tokens
    case requests
    case dollars
    case percent

    var displayName: String {
        switch self {
        case .tokens: "tokens"
        case .requests: "requests"
        case .dollars: "USD"
        case .percent: "%"
        }
    }
}

/// Where the numbers inside a ``QuotaAmount`` came from.
///
/// A count is only allowed to render as an exact `used / total` pair when the
/// provider reported both sides of it for that exact window. Anything AgentBar
/// computed locally — most importantly `percentage × configured plan limit` —
/// is a plan estimate and must never be presented as a real token count.
enum QuotaAmountProvenance: String, Hashable, Sendable, Codable, CaseIterable {
    case providerReported
    case planEstimate

    var isProviderReported: Bool { self == .providerReported }
}

/// Absolute usage counts, present only when the provider actually reports them.
///
/// AgentBar never derives "remaining tokens" from a percentage; a window with no
/// `QuotaAmount` renders as a percentage only.
struct QuotaAmount: Hashable, Sendable, Codable {
    let used: Double
    let total: Double?
    let unit: QuotaUnit
    let provenance: QuotaAmountProvenance

    init(
        used: Double,
        total: Double?,
        unit: QuotaUnit,
        provenance: QuotaAmountProvenance = .providerReported
    ) {
        self.used = used
        self.total = total
        self.unit = unit
        self.provenance = provenance
    }

    /// Older persisted payloads predate `provenance`. Decoding them as
    /// `planEstimate` keeps the fail-closed rule: an unlabelled count is never
    /// promoted to an exact token pair.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        used = try container.decode(Double.self, forKey: .used)
        total = try container.decodeIfPresent(Double.self, forKey: .total)
        unit = try container.decode(QuotaUnit.self, forKey: .unit)
        provenance = try container.decodeIfPresent(
            QuotaAmountProvenance.self,
            forKey: .provenance
        ) ?? .planEstimate
    }
}

/// One quota window. `primary` never implies "short window" — Codex reports the
/// window length explicitly and providers disagree about ordering.
struct QuotaWindow: Hashable, Sendable, Codable {
    let usedPercent: Int
    let durationMinutes: Int64?
    let resetsAt: Date?
    let amount: QuotaAmount?

    init(
        usedPercent: Int,
        durationMinutes: Int64? = nil,
        resetsAt: Date? = nil,
        amount: QuotaAmount? = nil
    ) {
        self.usedPercent = usedPercent
        self.durationMinutes = durationMinutes
        self.resetsAt = resetsAt
        self.amount = amount
    }

    var fraction: Double {
        min(max(Double(usedPercent) / 100, 0), 1)
    }

    func timeUntilReset(at referenceDate: Date) -> TimeInterval? {
        guard let resetsAt else { return nil }
        let interval = resetsAt.timeIntervalSince(referenceDate)
        return interval > 0 ? interval : nil
    }

    /// `5h`, `7d`, `30d` derived from the reported window length rather than from
    /// a hard-coded per-service label.
    var durationLabel: String? {
        guard let durationMinutes, durationMinutes > 0 else { return nil }
        let minutes = Double(durationMinutes)
        if minutes >= 1_440 {
            let days = Int((minutes / 1_440).rounded())
            return "\(days)d"
        }
        if minutes >= 60 {
            let hours = Int((minutes / 60).rounded())
            return "\(hours)h"
        }
        return "\(Int(minutes))m"
    }
}

/// A spend control configured on the account.
struct SpendControlLimit: Hashable, Sendable, Codable {
    /// Kept as a decimal string; converting through `Double` loses precision.
    let limitAmount: String?
    let reached: Bool

    init(limitAmount: String?, reached: Bool) {
        self.limitAmount = limitAmount
        self.reached = reached
    }
}

struct CreditSummary: Hashable, Sendable, Codable {
    /// Decimal string, formatted only at the point of display.
    let balance: String?
    let isUnlimited: Bool

    init(balance: String?, isUnlimited: Bool) {
        self.balance = balance
        self.isUnlimited = isUnlimited
    }
}

struct ResetCreditSummary: Hashable, Sendable, Codable {
    let available: Int
    let nextGrantAt: Date?

    init(available: Int, nextGrantAt: Date? = nil) {
        self.available = available
        self.nextGrantAt = nextGrantAt
    }
}

struct QuotaProvenance: Hashable, Sendable, Codable {
    let confidence: DataConfidence
    let integration: IntegrationID

    init(confidence: DataConfidence, integration: IntegrationID) {
        self.confidence = confidence
        self.integration = integration
    }

    var displayName: String {
        "\(confidence.displayName) · \(integration.rawValue)"
    }
}

struct QuotaBucket: Identifiable, Hashable, Sendable, Codable {
    let id: String
    let displayName: String?
    let primary: QuotaWindow?
    let secondary: QuotaWindow?
    let individualLimit: SpendControlLimit?
    let reachedType: String?

    init(
        id: String,
        displayName: String? = nil,
        primary: QuotaWindow? = nil,
        secondary: QuotaWindow? = nil,
        individualLimit: SpendControlLimit? = nil,
        reachedType: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.primary = primary
        self.secondary = secondary
        self.individualLimit = individualLimit
        self.reachedType = reachedType
    }

    var windows: [QuotaWindow] {
        [primary, secondary].compactMap { $0 }
    }
}

/// Provider-shaped quota state. The UI chip is a projection of this snapshot;
/// the snapshot itself keeps every bucket, window, credit, and spend-control
/// value the provider reported instead of flattening them into one percentage.
struct ProviderQuotaSnapshot: Identifiable, Hashable, Sendable {
    let provider: ProviderID
    let buckets: [QuotaBucket]
    let plan: String?
    let credits: CreditSummary?
    let spendControlReached: Bool?
    let resetCredits: ResetCreditSummary?
    let provenance: QuotaProvenance
    let observedAt: Date

    var id: ProviderID { provider }

    init(
        provider: ProviderID,
        buckets: [QuotaBucket],
        plan: String? = nil,
        credits: CreditSummary? = nil,
        spendControlReached: Bool? = nil,
        resetCredits: ResetCreditSummary? = nil,
        provenance: QuotaProvenance,
        observedAt: Date
    ) {
        self.provider = provider
        self.buckets = buckets
        self.plan = plan
        self.credits = credits
        self.spendControlReached = spendControlReached
        self.resetCredits = resetCredits
        self.provenance = provenance
        self.observedAt = observedAt
    }

    /// An empty snapshot renders as `Unavailable`, never as 0%.
    static func unavailable(
        provider: ProviderID,
        integration: IntegrationID,
        observedAt: Date
    ) -> ProviderQuotaSnapshot {
        ProviderQuotaSnapshot(
            provider: provider,
            buckets: [],
            provenance: QuotaProvenance(confidence: .unavailable, integration: integration),
            observedAt: observedAt
        )
    }

    var isAvailable: Bool {
        provenance.confidence != .unavailable && !buckets.isEmpty
    }

    /// Highest reported window usage across every bucket, used only for ordering.
    var peakFraction: Double {
        buckets.flatMap(\.windows).map(\.fraction).max() ?? 0
    }
}
