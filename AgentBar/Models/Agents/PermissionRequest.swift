import Foundation

/// What a harness is asking to do.
enum PermissionKind: String, Hashable, Sendable, Codable, CaseIterable {
    case command
    case fileWrite
    case fileRead
    case network
    case tool
    case other

    var displayName: String {
        switch self {
        case .command: "Run a command"
        case .fileWrite: "Write files"
        case .fileRead: "Read files"
        case .network: "Network access"
        case .tool: "Use a tool"
        case .other: "Take an action"
        }
    }

    var symbolName: String {
        switch self {
        case .command: "terminal"
        case .fileWrite: "square.and.pencil"
        case .fileRead: "doc.text.magnifyingglass"
        case .network: "network"
        case .tool: "wrench.and.screwdriver"
        case .other: "questionmark.circle"
        }
    }
}

/// A decision AgentBar can hand back to a synchronous permission hook.
///
/// Only `allowOnce` and `deny` are user-facing in v1. `abstain` means "AgentBar
/// made no decision"; it is never rendered as a third approval button, and it is
/// not the same thing as approving.
enum PermissionDecision: String, Hashable, Sendable, Codable, CaseIterable {
    case allowOnce
    case deny
    case abstain

    static let userFacing: [PermissionDecision] = [.deny, .allowOnce]

    var isUserFacing: Bool {
        Self.userFacing.contains(self)
    }

    var displayName: String {
        switch self {
        case .allowOnce: "Allow Once"
        case .deny: "Deny"
        case .abstain: "No decision"
        }
    }
}

/// Lifecycle of one permission request.
///
/// An AgentBar response is `delivered`, never immediately `applied`: Codex can
/// combine several hook decisions and Claude deny/ask rules can override an allow,
/// so the real outcome is only known after provider reconciliation.
enum RequestStatus: String, Hashable, Sendable, Codable, CaseIterable {
    case pending
    case delivered
    case applied
    case overridden
    case denied
    case expired
    case resolvedElsewhere

    var isTerminal: Bool {
        switch self {
        case .pending, .delivered: false
        case .applied, .overridden, .denied, .expired, .resolvedElsewhere: true
        }
    }

    /// Still occupying the attention queue: awaiting a human, or awaiting the
    /// provider's confirmation of what AgentBar sent.
    var isOutstanding: Bool {
        !isTerminal
    }

    /// A human still needs to choose Allow Once or Deny.
    var needsUserDecision: Bool {
        self == .pending
    }

    var displayName: String {
        switch self {
        case .pending: "Waiting for you"
        case .delivered: "Sent — awaiting provider"
        case .applied: "Applied"
        case .overridden: "Overridden by provider rules"
        case .denied: "Denied"
        case .expired: "Expired"
        case .resolvedElsewhere: "Resolved elsewhere"
        }
    }
}

/// What the provider reported after AgentBar delivered a decision, or what the
/// synchronous hook bridge returned when the provider has no later acknowledgement.
enum ProviderDecisionOutcome: String, Hashable, Sendable, Codable, CaseIterable {
    case applied
    case overridden
    case denied
    case needsInput
    case resolvedElsewhere

    var requestStatus: RequestStatus {
        switch self {
        case .applied: .applied
        case .overridden: .overridden
        case .denied: .denied
        case .needsInput: .resolvedElsewhere
        case .resolvedElsewhere: .resolvedElsewhere
        }
    }
}

enum RiskLevel: String, Hashable, Sendable, Codable, CaseIterable {
    case low
    case moderate
    case high
    case unrated

    var displayName: String {
        switch self {
        case .low: "Low risk"
        case .moderate: "Moderate risk"
        case .high: "High risk"
        case .unrated: "Unrated"
        }
    }
}

/// Where a risk label came from. AgentBar surfaces a provider assessment when one
/// exists and otherwise labels the request `Unrated`; it never invents a score.
enum RiskProvenance: String, Hashable, Sendable, Codable, CaseIterable {
    case providerReported
    case providerHeuristic
    case unavailable

    var displayName: String {
        switch self {
        case .providerReported: "Reported by provider"
        case .providerHeuristic: "Provider heuristic"
        case .unavailable: "No provider assessment"
        }
    }
}

struct RiskAssessment: Hashable, Sendable, Codable {
    let level: RiskLevel
    let rationale: String?
    let provenance: RiskProvenance

    init(level: RiskLevel, rationale: String? = nil, provenance: RiskProvenance) {
        self.level = level
        self.rationale = rationale
        self.provenance = provenance
    }

    static let unrated = RiskAssessment(level: .unrated, rationale: nil, provenance: .unavailable)
}

struct DecisionResolution: Hashable, Sendable, Codable {
    let decision: PermissionDecision
    let deliveredAt: Date
    var reconciledAt: Date?
    var note: String?

    init(
        decision: PermissionDecision,
        deliveredAt: Date,
        reconciledAt: Date? = nil,
        note: String? = nil
    ) {
        self.decision = decision
        self.deliveredAt = deliveredAt
        self.reconciledAt = reconciledAt
        self.note = note
    }
}

/// AgentBar's own hook deadline. Both installed providers default synchronous
/// command hooks to 600 seconds; AgentBar deliberately configures a shorter
/// window so a forgotten popover cannot block an agent for ten minutes.
enum PermissionDeadlinePolicy {
    static let defaultSeconds: TimeInterval = 120
    static let allowedSeconds: ClosedRange<TimeInterval> = 30...600

    /// Remaining time at which the card escalates its urgency (once, not repeatedly).
    static let urgentThresholdSeconds: TimeInterval = 30

    static func clamp(_ seconds: TimeInterval) -> TimeInterval {
        min(max(seconds, allowedSeconds.lowerBound), allowedSeconds.upperBound)
    }
}

/// An actionable request for a human decision.
struct PermissionRequest: Identifiable, Hashable, Sendable {
    let id: RequestID
    let sessionID: SessionID
    let provider: ProviderID
    let harness: HarnessID
    let kind: PermissionKind
    let title: String
    let summary: String
    /// Never retained. The initializer accepts a command string only long enough
    /// to evaluate ``requiresSecondConfirmation``, then discards it.
    let commandPreview: String?
    let workingDirectory: URL?
    let projectName: String?
    let model: ModelIdentity?
    let providerRisk: RiskAssessment?
    let interactionMode: SessionInteractionMode
    let availableDecisions: Set<PermissionDecision>
    let createdAt: Date
    let decisionDeadline: Date
    var status: RequestStatus
    var resolution: DecisionResolution?
    private let broadScopeHint: Bool

    init(
        id: RequestID,
        sessionID: SessionID,
        provider: ProviderID,
        harness: HarnessID,
        kind: PermissionKind,
        title: String,
        summary: String,
        commandPreview: String? = nil,
        workingDirectory: URL? = nil,
        projectName: String? = nil,
        model: ModelIdentity? = nil,
        providerRisk: RiskAssessment? = nil,
        interactionMode: SessionInteractionMode,
        availableDecisions: Set<PermissionDecision> = [.allowOnce, .deny],
        createdAt: Date,
        decisionDeadline: Date,
        status: RequestStatus = .pending,
        resolution: DecisionResolution? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.provider = provider
        self.harness = harness
        self.kind = kind
        self.title = title
        self.summary = summary
        self.broadScopeHint = Self.matchesBroadScope(commandPreview)
        self.commandPreview = nil
        self.workingDirectory = workingDirectory
        self.projectName = projectName
        self.model = model
        self.providerRisk = providerRisk
        self.interactionMode = interactionMode
        self.availableDecisions = availableDecisions
        self.createdAt = createdAt
        self.decisionDeadline = decisionDeadline
        self.status = status
        self.resolution = resolution
    }

    /// The risk shown on the card. Absent provider data reads as `Unrated`.
    var displayedRisk: RiskAssessment {
        providerRisk ?? .unrated
    }

    /// Decisions offered as buttons, in Deny-then-Allow order.
    var userFacingDecisions: [PermissionDecision] {
        PermissionDecision.userFacing.filter { availableDecisions.contains($0) }
    }

    func remainingTime(at referenceDate: Date) -> TimeInterval {
        max(decisionDeadline.timeIntervalSince(referenceDate), 0)
    }

    func isExpired(at referenceDate: Date) -> Bool {
        referenceDate >= decisionDeadline
    }

    func isUrgent(at referenceDate: Date) -> Bool {
        !isExpired(at: referenceDate)
            && remainingTime(at: referenceDate) <= PermissionDeadlinePolicy.urgentThresholdSeconds
    }

    /// Deterministic UI safeguard for obviously broad scopes. This is not a risk
    /// score and never contradicts the provider assessment; it only decides
    /// whether `Allow Once` needs a second confirmation step.
    var requiresSecondConfirmation: Bool {
        if displayedRisk.level == .high {
            return true
        }
        return broadScopeHint
    }

    static func matchesBroadScope(_ command: String?) -> Bool {
        guard let preview = command?.lowercased(), !preview.isEmpty else { return false }
        return broadScopePatterns.contains { preview.contains($0) }
    }

    private static let broadScopePatterns: [String] = [
        "rm -rf /",
        "rm -rf ~",
        "sudo ",
        "chmod -r 777",
        "curl | sh",
        "curl | bash",
        "| sh -c",
        "mkfs",
        "dd if=",
        ":(){:|:&};:"
    ]

    /// Keyboard focus starts on `Deny` for anything that is not clearly low risk
    /// and reversible.
    var defaultFocusedDecision: PermissionDecision {
        if displayedRisk.level == .low && !requiresSecondConfirmation {
            return .allowOnce
        }
        return .deny
    }
}
