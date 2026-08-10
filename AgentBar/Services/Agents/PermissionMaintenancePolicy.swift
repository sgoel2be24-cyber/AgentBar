import Foundation

/// Decides which permission cards have outlived the thing that asked for them.
///
/// Pure, so every rule here is testable without timers or sockets.
///
/// # Why this exists
///
/// Expiry used to be driven only by the hook handler that was blocking on a
/// decision: it polled until the deadline and then expired the request. That
/// covers the ordinary case and nothing else. If the agent is stopped
/// mid-prompt the handler is cancelled, and if AgentBar's hook server is torn
/// down the handler disappears entirely — in both cases nothing was left to
/// notice the deadline, and the card stayed on screen indefinitely. This policy
/// runs on wall-clock time regardless of who is still connected.
enum PermissionMaintenancePolicy {
    /// Frequent enough that a stale card disappears promptly, cheap enough to
    /// run forever: the work is a filter over a handful of in-memory requests.
    static let tickInterval: TimeInterval = 3

    /// How long a finished request stays visible before it is dropped from
    /// memory. Long enough to read the outcome, short enough not to accumulate.
    static let resolvedRetention: TimeInterval = 5 * 60

    /// Outstanding requests whose session has already finished.
    ///
    /// A request for a session AgentBar has never observed is deliberately left
    /// alone: the request often arrives before the first session snapshot, and
    /// abandoning it would race the agent. Only an explicitly finished session
    /// proves the asker is gone; anything else is left to the deadline.
    static func abandonableRequestIDs(
        requests: [PermissionRequest],
        sessions: [SessionID: AgentSession]
    ) -> [RequestID] {
        requests
            .filter { request in
                guard request.status.isOutstanding else { return false }
                guard let session = sessions[request.sessionID] else { return false }
                return session.state.isFinished
            }
            .map(\.id)
            .sorted { $0.rawValue < $1.rawValue }
    }
}
