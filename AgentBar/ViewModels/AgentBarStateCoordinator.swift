import Foundation

/// Wires the actor-owned reducer to the three `@MainActor` stores.
///
/// Adapters push normalized events in; the coordinator pulls one consistent
/// snapshot out and fans it to the session, permission, and quota stores.
/// Production attaches Codex/Claude hooks, desktop journals, Cursor, Buzz,
/// Antigravity, and the Codex App Server observer from `AppDelegate`.
@MainActor
final class AgentBarStateCoordinator {
    let sessionStore: AgentSessionStore
    let permissionStore: PermissionRequestStore
    let quotaStore: QuotaStore

    private let router: AgentEventRouter
    private var maintenanceTask: Task<Void, Never>?

    init(
        router: AgentEventRouter = AgentEventRouter(),
        sessionStore: AgentSessionStore = AgentSessionStore(),
        permissionStore: PermissionRequestStore = PermissionRequestStore(),
        quotaStore: QuotaStore = QuotaStore()
    ) {
        self.router = router
        self.sessionStore = sessionStore
        self.permissionStore = permissionStore
        self.quotaStore = quotaStore

        permissionStore.decisionHandler = { [weak self] requestID, decision in
            guard let self else { return }
            Task { await self.decide(requestID: requestID, decision: decision) }
        }
    }

    /// Seeds the stores from a prepared state without going through the reducer.
    /// Used by fixtures and previews.
    static func seeded(with state: AgentBarState) -> AgentBarStateCoordinator {
        let coordinator = AgentBarStateCoordinator(router: AgentEventRouter(state: state))
        coordinator.publish(state)
        return coordinator
    }

    @discardableResult
    func ingest(_ events: [AgentEvent]) async -> [ReducerOutcome] {
        let outcomes = await router.ingest(events)
        await refresh()
        return outcomes
    }

    @discardableResult
    func ingest(_ event: AgentEvent) async -> ReducerOutcome {
        let outcome = await router.ingest(event)
        await refresh()
        return outcome
    }

    /// Adapter seam for the pre-migration provider pipeline: legacy rows become
    /// provider-shaped snapshots before they reach any store.
    func ingestLegacyUsage(_ usage: [UsageData], at now: Date = Date()) async {
        let events = QuotaProjection.snapshots(from: usage).map { snapshot in
            AgentEvent(
                id: EventID("legacy-quota.\(snapshot.provider.rawValue).\(snapshot.observedAt.timeIntervalSince1970)"),
                integration: .legacyUsageProviders,
                occurredAt: now,
                payload: .quotaObserved(snapshot)
            )
        }
        await ingest(events)
    }

    @discardableResult
    func decide(
        requestID: RequestID,
        decision: PermissionDecision,
        at now: Date = Date()
    ) async -> DecisionOutcome {
        let outcome = await router.decide(requestID: requestID, decision: decision, at: now)
        await refresh()
        return outcome
    }

    /// Expires anything past its deadline. An expired request means AgentBar made
    /// no decision; the adapter still has to reconcile the provider's outcome.
    @discardableResult
    func expireRequests(at now: Date = Date()) async -> [RequestID] {
        let expired = await router.expireRequests(at: now)
        if !expired.isEmpty {
            await refresh()
        }
        return expired
    }

    /// Close out requests whose asking agent went away before deciding.
    @discardableResult
    func abandonRequests(_ ids: [RequestID], at now: Date = Date()) async -> [RequestID] {
        guard !ids.isEmpty else { return [] }
        let abandoned = await router.abandonRequests(ids, at: now)
        if !abandoned.isEmpty {
            await refresh()
        }
        return abandoned
    }

    /// Abandon everything still outstanding for one session.
    @discardableResult
    func abandonRequests(
        forSession sessionID: SessionID,
        at now: Date = Date()
    ) async -> [RequestID] {
        let ids = await router.outstandingRequestIDs(for: sessionID)
        return await abandonRequests(ids, at: now)
    }

    /// One maintenance pass: close out cards whose asker is gone, expire
    /// anything past its deadline, and drop long-resolved requests.
    ///
    /// Safe to call at any time and idempotent when there is nothing to do.
    func performMaintenance(at now: Date = Date()) async {
        let state = await router.snapshot()
        let abandonable = PermissionMaintenancePolicy.abandonableRequestIDs(
            requests: Array(state.requests.values),
            sessions: state.sessions
        )
        await router.abandonRequests(abandonable, at: now)
        await router.expireRequests(at: now)
        await router.pruneResolvedRequests(
            olderThan: PermissionMaintenancePolicy.resolvedRetention,
            at: now
        )
        await refresh()
    }

    /// Runs ``performMaintenance(at:)`` on a wall-clock tick, so a stale card
    /// disappears even when no hook handler is alive to notice.
    func startMaintenance() {
        guard maintenanceTask == nil else { return }
        maintenanceTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(
                    for: .seconds(PermissionMaintenancePolicy.tickInterval)
                )
                guard let self, !Task.isCancelled else { return }
                await self.performMaintenance()
            }
        }
    }

    func stopMaintenance() {
        maintenanceTask?.cancel()
        maintenanceTask = nil
    }

    func refresh() async {
        publish(await router.snapshot())
    }

    private func publish(_ state: AgentBarState) {
        sessionStore.apply(state)
        permissionStore.apply(state)
        quotaStore.apply(state)
    }
}
