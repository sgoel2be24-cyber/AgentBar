import Foundation

/// A normalized event from one integration adapter.
///
/// Every adapter converts its own transport payload into this shape; the reducer
/// never parses provider wire formats.
struct AgentEvent: Identifiable, Hashable, Sendable {
    let id: EventID
    let integration: IntegrationID
    let occurredAt: Date
    let payload: Payload

    init(id: EventID, integration: IntegrationID, occurredAt: Date, payload: Payload) {
        self.id = id
        self.integration = integration
        self.occurredAt = occurredAt
        self.payload = payload
    }

    enum Payload: Hashable, Sendable {
        /// A full session snapshot: inserts a new session or replaces a known one.
        case sessionObserved(AgentSession)
        /// A state transition for a session AgentBar already knows about.
        case sessionStateChanged(sessionID: SessionID, state: AgentState, activity: String?)
        /// Session-scoped model identity, which can change mid-run.
        case modelObserved(sessionID: SessionID, model: ModelIdentity)
        /// The session stopped; `state` records how.
        case sessionEnded(sessionID: SessionID, state: AgentState)
        /// A new actionable request for a human decision.
        case permissionRequested(PermissionRequest)
        /// The provider reported what happened to a decision AgentBar delivered.
        case permissionOutcomeObserved(requestID: RequestID, outcome: ProviderDecisionOutcome)
        /// The request was answered somewhere other than AgentBar.
        case permissionResolvedElsewhere(requestID: RequestID)
        /// A provider-shaped quota refresh.
        case quotaObserved(ProviderQuotaSnapshot)
        case hermesOverviewObserved(HermesOverview?)
        /// Install/trust/runtime health for one adapter.
        case integrationHealthChanged(IntegrationHealth)
    }

    /// The session an event applies to, when it applies to exactly one.
    var sessionID: SessionID? {
        switch payload {
        case .sessionObserved(let session): session.id
        case .sessionStateChanged(let sessionID, _, _): sessionID
        case .modelObserved(let sessionID, _): sessionID
        case .sessionEnded(let sessionID, _): sessionID
        case .permissionRequested(let request): request.sessionID
        case .permissionOutcomeObserved, .permissionResolvedElsewhere: nil
        case .quotaObserved, .integrationHealthChanged, .hermesOverviewObserved: nil
        }
    }
}

/// Why the reducer accepted or dropped an event. Returned rather than logged so
/// dedupe and freshness rules are directly testable.
enum ReducerOutcome: Hashable, Sendable {
    case applied
    case ignoredDuplicate
    case ignoredStale
    case ignoredUnknownSession
    case ignoredUnknownRequest
    case ignoredResolvedRequest
}

/// Result of a local user decision. First response wins; anything later is
/// rejected rather than silently overwriting the outcome.
enum DecisionOutcome: Hashable, Sendable {
    case delivered(PermissionRequest)
    case rejectedAlreadyResolved(RequestStatus)
    case rejectedExpired
    case rejectedUnsupportedDecision
    case unknownRequest
}
