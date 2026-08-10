import Foundation

/// Serializes every adapter's event stream through one owner of the reducer.
///
/// Adapters run concurrently; the actor is what makes "first response wins" and
/// the freshness rules meaningful rather than a race between two integrations.
actor AgentEventRouter {
    private var reducer: AgentStateReducer

    init(state: AgentBarState = .empty) {
        self.reducer = AgentStateReducer(state: state)
    }

    var state: AgentBarState {
        reducer.state
    }

    @discardableResult
    func ingest(_ event: AgentEvent) -> ReducerOutcome {
        reducer.apply(event)
    }

    @discardableResult
    func ingest(_ events: [AgentEvent]) -> [ReducerOutcome] {
        reducer.apply(events)
    }

    /// Routes a user decision back through the reducer. The caller is responsible
    /// for handing the returned request to the transport that created it.
    func decide(
        requestID: RequestID,
        decision: PermissionDecision,
        at now: Date = Date()
    ) -> DecisionOutcome {
        reducer.decide(requestID: requestID, decision: decision, at: now)
    }

    @discardableResult
    func expireRequests(at now: Date = Date()) -> [RequestID] {
        reducer.expireRequests(at: now)
    }

    @discardableResult
    func abandonRequests(_ ids: [RequestID], at now: Date = Date()) -> [RequestID] {
        reducer.abandonRequests(ids, at: now)
    }

    func outstandingRequestIDs(for sessionID: SessionID) -> [RequestID] {
        reducer.outstandingRequestIDs(for: sessionID)
    }

    func pruneResolvedRequests(olderThan maxAge: TimeInterval, at now: Date = Date()) {
        reducer.pruneResolvedRequests(olderThan: maxAge, at: now)
    }

    func snapshot() -> AgentBarState {
        reducer.state
    }
}
