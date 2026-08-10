import Foundation
import Combine

/// `@MainActor` projection of the pending-permission queue.
///
/// Pending approvals live in memory only and expire quickly; nothing here is
/// persisted, and no decision is ever made on the user's behalf.
@MainActor
final class PermissionRequestStore: ObservableObject {
    @Published private(set) var outstanding: [PermissionRequest] = []
    @Published private(set) var pending: [PermissionRequest] = []
    @Published private(set) var awaitingProvider: [PermissionRequest] = []
    @Published private(set) var resolved: [PermissionRequest] = []

    /// Set by the coordinator so a card can route a decision back to the exact
    /// transport that created the request.
    var decisionHandler: ((RequestID, PermissionDecision) -> Void)?

    init() {}

    init(state: AgentBarState) {
        apply(state)
    }

    convenience init(requests: [PermissionRequest]) {
        var state = AgentBarState()
        for request in requests {
            state.requests[request.id] = request
        }
        self.init(state: state)
    }

    func apply(_ state: AgentBarState) {
        outstanding = state.outstandingRequests
        pending = state.pendingRequests
        awaitingProvider = state.requestsAwaitingProvider
        resolved = state.resolvedRequests
    }

    func decide(_ requestID: RequestID, _ decision: PermissionDecision) {
        decisionHandler?(requestID, decision)
    }

    var isEmpty: Bool {
        outstanding.isEmpty && resolved.isEmpty
    }

    /// The soonest deadline still awaiting a human, used to drive the countdown tick.
    var nextDeadline: Date? {
        pending.map(\.decisionDeadline).min()
    }
}
