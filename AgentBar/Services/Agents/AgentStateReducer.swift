import Foundation

/// The whole observable world: sessions, outstanding requests, provider quota, and
/// integration health. Deliberately separate from the legacy `UsageData` row model.
struct AgentBarState: Hashable, Sendable {
    var hermesOverview: HermesOverview?
    var sessions: [SessionID: AgentSession] = [:]
    var requests: [RequestID: PermissionRequest] = [:]
    var quota: [ProviderID: ProviderQuotaSnapshot] = [:]
    var health: [IntegrationID: IntegrationHealth] = [:]

    init(
        sessions: [SessionID: AgentSession] = [:],
        requests: [RequestID: PermissionRequest] = [:],
        quota: [ProviderID: ProviderQuotaSnapshot] = [:],
        health: [IntegrationID: IntegrationHealth] = [:]
    ) {
        self.sessions = sessions
        self.requests = requests
        self.quota = quota
        self.health = health
    }

    static let empty = AgentBarState()
}

// MARK: - Projections

extension AgentBarState {
    /// Requests still awaiting a human, or awaiting the provider's confirmation of
    /// a decision AgentBar already delivered. Soonest deadline first.
    var outstandingRequests: [PermissionRequest] {
        requests.values
            .filter { $0.status.isOutstanding }
            .sorted { lhs, rhs in
                if lhs.decisionDeadline != rhs.decisionDeadline {
                    return lhs.decisionDeadline < rhs.decisionDeadline
                }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }

    /// Requests that still require a human choice. Delivered requests remain
    /// outstanding for provider reconciliation, but must not keep the menu-bar
    /// attention badge lit after the user has already responded.
    var pendingRequests: [PermissionRequest] {
        outstandingRequests.filter { $0.status.needsUserDecision }
    }

    /// Decisions sent to a provider but not yet reconciled as applied or
    /// overridden.
    var requestsAwaitingProvider: [PermissionRequest] {
        outstandingRequests.filter { $0.status == .delivered }
    }

    /// Recently finished requests, newest first, so an expired card can explain
    /// the reconciled outcome instead of vanishing.
    var resolvedRequests: [PermissionRequest] {
        requests.values
            .filter { $0.status.isTerminal }
            .sorted { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt > rhs.createdAt
                }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }

    /// Live sessions that need a human, highest priority first.
    var attentionSessions: [AgentSession] {
        sortedByAttention(sessions.values.filter { $0.state.needsAttention })
    }

    /// Live sessions that do not need a human, including blocked ones.
    var workingSessions: [AgentSession] {
        sortedByAttention(sessions.values.filter { $0.state.isActive && !$0.state.needsAttention })
    }

    /// Finished sessions, most recently updated first.
    var recentSessions: [AgentSession] {
        sessions.values
            .filter { $0.state.isFinished }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.id.rawValue < rhs.id.rawValue
            }
    }

    /// Header counts. `needsAttention` counts sessions blocked on a human plus
    /// outstanding requests whose session is not already counted.
    var summary: AgentActivitySummary {
        let working = sessions.values.filter { $0.state.isWorking }.count
        var attentionSessionIDs = Set(sessions.values.filter { $0.state.needsAttention }.map(\.id))
        for request in pendingRequests {
            attentionSessionIDs.insert(request.sessionID)
        }
        return AgentActivitySummary(working: working, needsAttention: attentionSessionIDs.count)
    }

    /// Provider quota snapshots, busiest first, then by provider for stability.
    var quotaSnapshots: [ProviderQuotaSnapshot] {
        quota.values.sorted { lhs, rhs in
            if lhs.peakFraction != rhs.peakFraction {
                return lhs.peakFraction > rhs.peakFraction
            }
            return lhs.provider.rawValue < rhs.provider.rawValue
        }
    }

    var integrations: [IntegrationHealth] {
        health.values.sorted { $0.integration.rawValue < $1.integration.rawValue }
    }

    private func sortedByAttention(_ input: some Sequence<AgentSession>) -> [AgentSession] {
        input.sorted { lhs, rhs in
            if lhs.state.attentionPriority != rhs.state.attentionPriority {
                return lhs.state.attentionPriority < rhs.state.attentionPriority
            }
            if lhs.updatedAt != rhs.updatedAt {
                return lhs.updatedAt > rhs.updatedAt
            }
            return lhs.id.rawValue < rhs.id.rawValue
        }
    }
}

/// Pure state machine over ``AgentEvent``.
///
/// Enforces request idempotency, event freshness, and valid decision transitions
/// so two integration streams cannot race a session into an incoherent state.
/// It performs no I/O and takes every "now" explicitly, so every rule is testable.
struct AgentStateReducer: Sendable {
    private(set) var state: AgentBarState
    private var seenEventIDs: Set<EventID> = []
    private var seenEventOrder: [EventID] = []

    /// Bounded so a long-running app cannot grow the dedupe set without limit.
    static let dedupeWindow = 512

    init(state: AgentBarState = .empty) {
        self.state = state
    }

    @discardableResult
    mutating func apply(_ event: AgentEvent) -> ReducerOutcome {
        guard !seenEventIDs.contains(event.id) else {
            return .ignoredDuplicate
        }
        let outcome = reduce(event)
        // Only remember events that were actually considered, so a replayed event
        // is still rejected as a duplicate rather than re-applied.
        rememberEventID(event.id)
        return outcome
    }

    @discardableResult
    mutating func apply(_ events: [AgentEvent]) -> [ReducerOutcome] {
        events.map { apply($0) }
    }

    // MARK: - Local decisions

    /// Record a decision the user made in AgentBar. The request becomes
    /// `delivered`, never `applied`: only the provider can confirm the real outcome.
    mutating func decide(
        requestID: RequestID,
        decision: PermissionDecision,
        at now: Date
    ) -> DecisionOutcome {
        guard var request = state.requests[requestID] else {
            return .unknownRequest
        }
        guard request.status == .pending else {
            return .rejectedAlreadyResolved(request.status)
        }
        guard !request.isExpired(at: now) else {
            return .rejectedExpired
        }
        guard request.availableDecisions.contains(decision), decision.isUserFacing else {
            return .rejectedUnsupportedDecision
        }

        request.status = .delivered
        request.resolution = DecisionResolution(decision: decision, deliveredAt: now)
        state.requests[requestID] = request
        return .delivered(request)
    }

    /// Expire every outstanding request whose deadline has passed.
    ///
    /// An expired request means AgentBar made no decision. It does not mean the
    /// request was approved, and the adapter still has to reconcile what the
    /// provider actually did.
    @discardableResult
    mutating func expireRequests(at now: Date) -> [RequestID] {
        var expired: [RequestID] = []
        for (id, request) in state.requests where request.status == .pending {
            guard request.isExpired(at: now) else { continue }
            var updated = request
            updated.status = .expired
            updated.resolution = DecisionResolution(
                decision: .abstain,
                deliveredAt: now,
                reconciledAt: nil,
                note: request.interactionMode.noDecisionOutcomeDescription
            )
            state.requests[id] = updated
            expired.append(id)
        }
        return expired.sorted { $0.rawValue < $1.rawValue }
    }

    /// Close out a request whose asking agent went away before deciding.
    ///
    /// This is the "I stopped the agent mid-prompt" case. The hook that was
    /// blocking on AgentBar is gone, so no decision can ever be delivered and no
    /// provider outcome will ever arrive — waiting for the deadline would leave
    /// a card demanding attention for a session that no longer exists.
    ///
    /// It is recorded as `.expired` with an `.abstain` resolution because that
    /// is the truth: AgentBar decided nothing. The note says why, rather than
    /// reusing the interaction-mode text, which describes a live agent falling
    /// back to its own prompt.
    @discardableResult
    mutating func abandonRequests(
        _ ids: [RequestID],
        at now: Date,
        note: String = AgentStateReducer.abandonedNote
    ) -> [RequestID] {
        var abandoned: [RequestID] = []
        for id in ids {
            guard let request = state.requests[id], request.status.isOutstanding else {
                continue
            }
            var updated = request
            updated.status = .expired
            updated.resolution = DecisionResolution(
                decision: .abstain,
                deliveredAt: now,
                reconciledAt: now,
                note: note
            )
            state.requests[id] = updated
            abandoned.append(id)
        }
        return abandoned.sorted { $0.rawValue < $1.rawValue }
    }

    static let abandonedNote = "The agent stopped before a decision was made."

    /// Every outstanding request belonging to a session, used when a session
    /// ends or goes inactive while it still has a card on screen.
    func outstandingRequestIDs(for sessionID: SessionID) -> [RequestID] {
        state.requests.values
            .filter { $0.sessionID == sessionID && $0.status.isOutstanding }
            .map(\.id)
    }

    /// Drop finished requests older than `maxAge`. Pending approvals stay in memory
    /// only, and resolved ones do not need to be retained.
    mutating func pruneResolvedRequests(olderThan maxAge: TimeInterval, at now: Date) {
        state.requests = state.requests.filter { _, request in
            guard request.status.isTerminal else { return true }
            return now.timeIntervalSince(request.createdAt) < maxAge
        }
    }

    // MARK: - Event reduction

    private mutating func reduce(_ event: AgentEvent) -> ReducerOutcome {
        switch event.payload {
        case .sessionObserved(let session):
            return applySessionObserved(session, at: event.occurredAt)

        case .sessionStateChanged(let sessionID, let state, let activity):
            return applySessionStateChange(
                sessionID: sessionID,
                newState: state,
                activity: activity,
                at: event.occurredAt
            )

        case .modelObserved(let sessionID, let model):
            return applyModelObserved(sessionID: sessionID, model: model, at: event.occurredAt)

        case .sessionEnded(let sessionID, let endState):
            return applySessionStateChange(
                sessionID: sessionID,
                newState: endState,
                activity: nil,
                at: event.occurredAt
            )

        case .permissionRequested(let request):
            return applyPermissionRequested(request)

        case .permissionOutcomeObserved(let requestID, let outcome):
            return applyPermissionOutcome(requestID: requestID, outcome: outcome, at: event.occurredAt)

        case .permissionResolvedElsewhere(let requestID):
            return applyPermissionOutcome(
                requestID: requestID,
                outcome: .resolvedElsewhere,
                at: event.occurredAt
            )

        case .hermesOverviewObserved(let overview):
            state.hermesOverview = overview
            return .applied

        case .quotaObserved(let snapshot):
            return applyQuotaObserved(snapshot)

        case .integrationHealthChanged(let health):
            state.health[health.integration] = health
            return .applied
        }
    }

    private mutating func applySessionObserved(
        _ session: AgentSession,
        at occurredAt: Date
    ) -> ReducerOutcome {
        if let existing = state.sessions[session.id] {
            if existing.updatedAt > occurredAt {
                return .ignoredStale
            }
            // A newer polling snapshot can still carry explicitly stale state
            // (Codex App Server reports `notLoaded` this way). It must not erase
            // an exact lifecycle observation from hooks or local journals.
            if existing.source.confidence == .exact,
               session.source.confidence != .exact {
                return .ignoredStale
            }
        }
        var updated = session
        updated.updatedAt = max(session.updatedAt, occurredAt)
        // A late-arriving snapshot must not erase a model identity we already know.
        if updated.model == nil, let knownModel = state.sessions[session.id]?.model {
            updated.model = knownModel
        }
        // Lifecycle updates such as prompt submission and permission requests do
        // not repeat the original start time. Keep the exact first observation.
        if updated.startedAt == nil, let knownStart = state.sessions[session.id]?.startedAt {
            updated.startedAt = knownStart
        }
        // Local journals know the exact model and activity but use generic names
        // such as “Codex Desktop”. Preserve the richer task title learned from
        // App Server when both observations describe the same session.
        if Self.isGenericHarnessName(updated.displayName),
           let knownName = state.sessions[session.id]?.displayName,
           !Self.isGenericHarnessName(knownName) {
            updated.displayName = knownName
        }
        state.sessions[session.id] = updated
        return .applied
    }

    private static func isGenericHarnessName(_ name: String) -> Bool {
        switch name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "codex", "codex desktop", "codex thread", "claude", "claude code", "claude subagent":
            true
        default:
            false
        }
    }

    private mutating func applySessionStateChange(
        sessionID: SessionID,
        newState: AgentState,
        activity: String?,
        at occurredAt: Date
    ) -> ReducerOutcome {
        // Sessions that started before hook installation are only discovered by
        // their next full observation, so a bare transition is dropped visibly
        // rather than synthesising a session with invented identity.
        guard var session = state.sessions[sessionID] else {
            return .ignoredUnknownSession
        }
        guard occurredAt >= session.updatedAt else {
            return .ignoredStale
        }

        session.state = newState
        session.currentActivity = newState.isFinished ? nil : activity
        session.updatedAt = occurredAt
        state.sessions[sessionID] = session
        return .applied
    }

    private mutating func applyModelObserved(
        sessionID: SessionID,
        model: ModelIdentity,
        at occurredAt: Date
    ) -> ReducerOutcome {
        guard var session = state.sessions[sessionID] else {
            return .ignoredUnknownSession
        }
        if let existing = session.model, existing.observedAt > model.observedAt {
            return .ignoredStale
        }
        session.model = model
        session.updatedAt = max(session.updatedAt, occurredAt)
        state.sessions[sessionID] = session
        return .applied
    }

    private mutating func applyPermissionRequested(_ request: PermissionRequest) -> ReducerOutcome {
        // A repeated request id is the transport retrying, not a second approval.
        if let existing = state.requests[request.id] {
            return existing.status.isTerminal ? .ignoredResolvedRequest : .ignoredDuplicate
        }
        state.requests[request.id] = request
        return .applied
    }

    private mutating func applyPermissionOutcome(
        requestID: RequestID,
        outcome: ProviderDecisionOutcome,
        at occurredAt: Date
    ) -> ReducerOutcome {
        guard var request = state.requests[requestID] else {
            return .ignoredUnknownRequest
        }
        if request.status.isTerminal {
            // A synchronous bridge may optimistically close the card when its
            // response is returned. If a provider later reports a different
            // authoritative outcome, allow that newer correction through.
            guard request.resolution?.decision.isUserFacing == true,
                  request.status != outcome.requestStatus,
                  occurredAt >= (request.resolution?.reconciledAt ?? .distantPast) else {
                return .ignoredResolvedRequest
            }
        }

        request.status = outcome.requestStatus
        if var resolution = request.resolution {
            resolution.reconciledAt = occurredAt
            request.resolution = resolution
        } else {
            // The provider resolved a request AgentBar never answered.
            request.resolution = DecisionResolution(
                decision: .abstain,
                deliveredAt: occurredAt,
                reconciledAt: occurredAt,
                note: request.interactionMode.noDecisionOutcomeDescription
            )
        }
        state.requests[requestID] = request
        return .applied
    }

    private mutating func applyQuotaObserved(_ snapshot: ProviderQuotaSnapshot) -> ReducerOutcome {
        if let existing = state.quota[snapshot.provider], existing.observedAt > snapshot.observedAt {
            return .ignoredStale
        }
        state.quota[snapshot.provider] = snapshot
        return .applied
    }

    private mutating func rememberEventID(_ id: EventID) {
        seenEventIDs.insert(id)
        seenEventOrder.append(id)
        guard seenEventOrder.count > Self.dedupeWindow else { return }
        let overflow = seenEventOrder.count - Self.dedupeWindow
        for expired in seenEventOrder.prefix(overflow) {
            seenEventIDs.remove(expired)
        }
        seenEventOrder.removeFirst(overflow)
    }
}
