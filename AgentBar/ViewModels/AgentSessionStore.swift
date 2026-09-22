import Foundation
import Combine

/// `@MainActor` projection of session state for the UI.
///
/// It derives ordering and attention summaries; it never parses provider payloads
/// and never mutates state itself. The actor-owned reducer remains the only writer.
@MainActor
final class AgentSessionStore: ObservableObject {
    @Published private(set) var hermesOverview: HermesOverview?
    @Published private(set) var attentionSessions: [AgentSession] = []
    @Published private(set) var workingSessions: [AgentSession] = []
    @Published private(set) var openSessions: [AgentSession] = []
    @Published private(set) var recentSessions: [AgentSession] = []
    @Published private(set) var summary: AgentActivitySummary = .empty

    init() {}

    init(state: AgentBarState) {
        apply(state)
    }

    convenience init(sessions: [AgentSession]) {
        var state = AgentBarState()
        for session in sessions {
            state.sessions[session.id] = session
        }
        self.init(state: state)
    }

    func apply(_ state: AgentBarState) {
        hermesOverview = state.hermesOverview
        attentionSessions = state.attentionSessions
        workingSessions = state.workingSessions
        openSessions = state.recentSessions.filter { $0.provider == .hermes && $0.state == .inactive }
        recentSessions = state.recentSessions.filter { !($0.provider == .hermes && $0.state == .inactive) }
        summary = state.summary
    }

    var isEmpty: Bool {
        attentionSessions.isEmpty && workingSessions.isEmpty && recentSessions.isEmpty && openSessions.isEmpty
    }
}
