import Foundation

/// Runtime state of one observed agent session.
///
/// `paused`, `usageLimited`, and `budgetLimited` are projected only when a harness
/// supplies goal-level data; on Codex 0.146.0 they are `ThreadGoalStatus` values
/// rather than ordinary thread statuses, so they are never inferred from silence.
enum AgentState: String, Hashable, Sendable, Codable, CaseIterable {
    case working
    case waitingPermission
    case waitingInput
    case paused
    case usageLimited
    case budgetLimited
    case autoApproving
    case completed
    case failed
    case inactive
    case disconnected

    /// Attention ordering used by both the popover and the status item.
    /// Permission beats input, input beats failure, failure beats working, working beats idle.
    var attentionPriority: Int {
        switch self {
        case .waitingPermission: 0
        case .waitingInput: 1
        case .failed: 2
        case .usageLimited: 3
        case .budgetLimited: 4
        case .disconnected: 5
        case .paused: 6
        case .working: 7
        case .autoApproving: 8
        case .completed: 9
        case .inactive: 10
        }
    }

    /// A human decision is required before the agent can continue.
    var needsAttention: Bool {
        self == .waitingPermission || self == .waitingInput
    }

    /// The agent is making progress on its own.
    var isWorking: Bool {
        self == .working || self == .autoApproving
    }

    /// The session is alive but cannot progress without an external change.
    var isBlocked: Bool {
        switch self {
        case .paused, .usageLimited, .budgetLimited: true
        default: false
        }
    }

    /// The session has stopped; it belongs in `Recent` rather than `Working`.
    var isFinished: Bool {
        switch self {
        case .completed, .failed, .inactive, .disconnected: true
        default: false
        }
    }

    /// Live sessions, including ones blocked on a human or a quota window.
    var isActive: Bool {
        !isFinished
    }

    var displayName: String {
        switch self {
        case .working: "Working"
        case .waitingPermission: "Needs permission"
        case .waitingInput: "Needs input"
        case .paused: "Paused"
        case .usageLimited: "Usage limited"
        case .budgetLimited: "Budget limited"
        case .autoApproving: "Auto-approving"
        case .completed: "Completed"
        case .failed: "Failed"
        case .inactive: "Inactive"
        case .disconnected: "Disconnected"
        }
    }

    /// SF Symbol used alongside colour, so state is never signalled by colour alone.
    var symbolName: String {
        switch self {
        case .working: "circle.dotted"
        case .waitingPermission: "exclamationmark.shield"
        case .waitingInput: "questionmark.bubble"
        case .paused: "pause.circle"
        case .usageLimited: "gauge.with.dots.needle.67percent"
        case .budgetLimited: "creditcard"
        case .autoApproving: "bolt.badge.automatic"
        case .completed: "checkmark.circle"
        case .failed: "xmark.octagon"
        case .inactive: "moon.zzz"
        case .disconnected: "bolt.horizontal.circle"
        }
    }
}

/// How a model identity was learned. AgentBar never infers a model from the
/// account plan; if no source reported one, the session shows `Model unavailable`.
enum IdentityProvenance: String, Hashable, Sendable, Codable, CaseIterable {
    case hookEvent
    case statusLine
    case appServer
    case cliDiscovery
    case localSessionMetadata

    var displayName: String {
        switch self {
        case .hookEvent: "Hook event"
        case .statusLine: "Status line"
        case .appServer: "App Server"
        case .cliDiscovery: "CLI discovery"
        case .localSessionMetadata: "Local session metadata"
        }
    }
}

/// The harness and model actually used by a session.
///
/// Session-scoped because different agents may use different models, and a single
/// run may change model mid-flight. The raw identifier is preserved for diagnostics.
struct ModelIdentity: Hashable, Sendable, Codable {
    let identifier: String
    let displayName: String
    let reasoningEffortOrVariant: String?
    let provenance: IdentityProvenance
    let observedAt: Date

    init(
        identifier: String,
        displayName: String,
        reasoningEffortOrVariant: String? = nil,
        provenance: IdentityProvenance,
        observedAt: Date
    ) {
        self.identifier = identifier
        self.displayName = displayName
        self.reasoningEffortOrVariant = reasoningEffortOrVariant
        self.provenance = provenance
        self.observedAt = observedAt
    }

    /// `gpt-5.6 · xhigh`, degrading to `gpt-5.6` when the harness exposes a model
    /// but no reasoning effort (the common hook-only Codex case).
    var compactLabel: String {
        guard let variant = Self.normalized(reasoningEffortOrVariant) else {
            return displayName
        }
        return "\(displayName) · \(variant)"
    }

    private static func normalized(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// Whether a session can fall back to the harness's own approval prompt.
///
/// "Fail open to the native prompt" is only valid where a prompt surface exists.
/// A headless session that receives no hook decision is denied by the provider.
enum SessionInteractionMode: String, Hashable, Sendable, Codable, CaseIterable {
    case promptCapable
    case headless
    case unknown

    /// What happens when AgentBar makes no decision before the deadline.
    var noDecisionOutcomeDescription: String {
        switch self {
        case .promptCapable: "No decision returns control to the agent's own prompt."
        case .headless: "No decision means the provider denies this tool call."
        case .unknown: "No decision leaves the outcome to the provider."
        }
    }
}

/// One observed agent session. This is the store's unit of state; it is never
/// merged into the legacy `UsageData` row model.
struct AgentSession: Identifiable, Hashable, Sendable {
    let id: SessionID
    let provider: ProviderID
    let harness: HarnessID
    var displayName: String
    var projectName: String?
    var workingDirectory: URL?
    var parentID: SessionID?
    var model: ModelIdentity?
    var state: AgentState
    var currentActivity: String?
    var startedAt: Date?
    var updatedAt: Date
    var source: SourceProvenance

    init(
        id: SessionID,
        provider: ProviderID,
        harness: HarnessID,
        displayName: String,
        projectName: String? = nil,
        workingDirectory: URL? = nil,
        parentID: SessionID? = nil,
        model: ModelIdentity? = nil,
        state: AgentState,
        currentActivity: String? = nil,
        startedAt: Date? = nil,
        updatedAt: Date,
        source: SourceProvenance
    ) {
        self.id = id
        self.provider = provider
        self.harness = harness
        self.displayName = displayName
        self.projectName = projectName
        self.workingDirectory = workingDirectory
        self.parentID = parentID
        self.model = model
        self.state = state
        self.currentActivity = currentActivity
        self.startedAt = startedAt
        self.updatedAt = updatedAt
        self.source = source
    }

    var stateSymbolName: String {
        provider == .hermes && state == .inactive ? "terminal" : state.symbolName
    }

    var stateLabel: String {
        provider == .hermes && state == .inactive ? "Open" : state.displayName
    }

    var isSubagent: Bool {
        parentID != nil
    }

    /// `Codex · gpt-5.6 · xhigh`, degrading to `Codex · gpt-5.6`, then to
    /// `Codex · Model unavailable` rather than guessing.
    var harnessModelLabel: String {
        guard let model else {
            return "\(harness.displayName) · Model unavailable"
        }
        return "\(harness.displayName) · \(model.compactLabel)"
    }

    func elapsed(at referenceDate: Date) -> TimeInterval? {
        guard let startedAt else { return nil }
        let interval = referenceDate.timeIntervalSince(startedAt)
        return interval >= 0 ? interval : nil
    }
}

/// Header summary for the popover and the status item.
struct AgentActivitySummary: Hashable, Sendable {
    let working: Int
    let needsAttention: Int

    static let empty = AgentActivitySummary(working: 0, needsAttention: 0)

    /// `3 working · 1 needs you`, collapsing to `No active agents` when idle.
    var headline: String {
        var parts: [String] = []
        if working > 0 {
            parts.append("\(working) working")
        }
        if needsAttention > 0 {
            parts.append("\(needsAttention) needs you")
        }
        return parts.isEmpty ? "No active agents" : parts.joined(separator: " · ")
    }
}
