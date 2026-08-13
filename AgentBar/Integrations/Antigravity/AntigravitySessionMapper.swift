import Foundation

/// Maps content-blind Antigravity conversation metadata onto ``AgentSession``.
enum AntigravitySessionMapper {

    /// The step status Antigravity writes for a finished step. Observed as `3`
    /// across every step of a completed run on 2026-08-14.
    ///
    /// Other values exist (the column defaults to `0`) but no live run has been
    /// sampled, so they are treated as unknown rather than guessed at — which is
    /// why activity is decided by step growth instead of by this value.
    static let finishedStatus = 3

    /// A conversation is working when it wrote new steps since the last poll.
    ///
    /// The same rule as Cursor, for the same reason: neither editor exposes a
    /// trustworthy "is generating" flag on disk, but both append conversation
    /// rows as their agent works. Silence produces no growth and therefore no
    /// working state.
    static func state(
        conversation: AntigravityConversation,
        isStreaming: Bool
    ) -> AgentState {
        if isStreaming { return .working }
        // A conversation with no steps has been created but never run.
        guard conversation.stepCount > 0 else { return .inactive }
        return conversation.latestStatus == finishedStatus ? .completed : .inactive
    }

    /// Short reference for the row, from the conversation UUID.
    ///
    /// Antigravity's own conversation titles are derived from the user's first
    /// message — prompt content — so they are never read. The full transcript
    /// sitting beside the database is likewise never opened.
    static func displayName(for conversation: AntigravityConversation) -> String {
        let head = conversation.id.split(separator: "-").first.map(String.init)
            ?? conversation.id
        return "Antigravity \(head.prefix(8))"
    }

    static func session(
        conversation: AntigravityConversation,
        isStreaming: Bool,
        lastActivityAt: Date?,
        observedAt: Date
    ) -> AgentSession? {
        let state = state(conversation: conversation, isStreaming: isStreaming)
        // A conversation that has never run is not worth a row.
        guard conversation.stepCount > 0 else { return nil }

        // Monotonic, for the same reason as Cursor: the reducer drops any
        // observation older than the one it holds, so the timestamp must never
        // fall back when a run ends.
        let reported = conversation.updatedAt ?? observedAt
        let updatedAt = [reported, lastActivityAt].compactMap { $0 }.max() ?? observedAt

        return AgentSession(
            id: SessionID("antigravity:\(conversation.id)"),
            provider: .antigravity,
            harness: .antigravityIDE,
            displayName: displayName(for: conversation),
            projectName: nil,
            workingDirectory: nil,
            parentID: nil,
            // Antigravity records no model identifier in the conversation
            // database, so the card says `Model unavailable` rather than
            // assuming a Gemini version.
            model: nil,
            state: state,
            currentActivity: nil,
            startedAt: nil,
            updatedAt: updatedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .antigravityLocalSession,
                observedAt: observedAt
            )
        )
    }
}
