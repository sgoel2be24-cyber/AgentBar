import Foundation

/// Main-actor bridge between synchronous Codex permission hooks and the in-memory
/// AgentBar stores. No requests or decisions are persisted.
@MainActor
final class CodexHookBridgeController {
    private let coordinator: AgentBarStateCoordinator
    private let now: @Sendable () -> Date
    private let pollNanoseconds: UInt64

    init(
        coordinator: AgentBarStateCoordinator,
        now: @escaping @Sendable () -> Date = Date.init,
        pollNanoseconds: UInt64 = 100_000_000
    ) {
        self.coordinator = coordinator
        self.now = now
        self.pollNanoseconds = pollNanoseconds
    }

    func handle(_ input: CodexHookInput) async -> String? {
        let observedAt = now()
        let mapping = CodexHookEventMapper.map(input, observedAt: observedAt)
        await coordinator.ingest(mapping.events)

        guard let requestID = mapping.permissionRequestID else { return nil }
        let deadline = observedAt.addingTimeInterval(PermissionDeadlinePolicy.defaultSeconds)

        while now() < deadline {
            if let decision = deliveredDecision(for: requestID) {
                await reconcileReturnedResponse(
                    requestID: requestID,
                    decision: decision,
                    at: now()
                )
                return CodexHookResponse.permission(decision)
            }
            // Cancellation means the hook that was blocking on us is gone —
            // the agent was stopped mid-prompt. No decision can be delivered
            // and no provider outcome will ever arrive, so the card is closed
            // out now instead of demanding attention until the deadline (or
            // forever, which is what happened while this exited the loop and
            // then called `expireRequests` with the deadline still in future).
            if Task.isCancelled {
                await coordinator.abandonRequests([requestID], at: now())
                return nil
            }
            try? await Task.sleep(nanoseconds: pollNanoseconds)
        }

        await coordinator.expireRequests(at: now())
        return nil
    }

    private func deliveredDecision(for requestID: RequestID) -> PermissionDecision? {
        let requests = coordinator.permissionStore.outstanding + coordinator.permissionStore.resolved
        return requests.first { $0.id == requestID }?.resolution?.decision
    }

    /// Codex's hook protocol is synchronous: returning this response is the
    /// acknowledgement AgentBar can observe. There is no later "accepted"
    /// callback, so leaving the request in `delivered` would make it wait forever.
    private func reconcileReturnedResponse(
        requestID: RequestID,
        decision: PermissionDecision,
        at returnedAt: Date
    ) async {
        let outcome: ProviderDecisionOutcome = decision == .deny ? .denied : .applied
        await coordinator.ingest(
            AgentEvent(
                id: EventID("codex-hook.permission-response.\(requestID.rawValue)"),
                integration: .codexHooks,
                occurredAt: returnedAt,
                payload: .permissionOutcomeObserved(requestID: requestID, outcome: outcome)
            )
        )
    }
}
