import Foundation

/// Turns Buzz's local agent registry into AgentBar sessions.
///
/// Pure, so the "which agents are actually working" rule is testable without
/// touching the registry or the process table.
enum BuzzAgentMapper {

    /// The single most important rule in this integration.
    ///
    /// Buzz marks **every** configured agent `is_active: true` — the live
    /// registry had 30 active agents and none running. `is_active` means
    /// *enabled*, not *working*. An agent counts as working only when Buzz
    /// recorded a pid for it **and** that process is still alive; anything else
    /// is a definition sitting idle.
    static func isWorking(
        definition: BuzzAgentDefinition,
        livePIDs: Set<Int>
    ) -> Bool {
        guard let pid = definition.runtimePID, pid > 0 else { return false }
        return livePIDs.contains(pid)
    }

    /// Buzz runs each agent on a named harness. Mapping it through keeps the
    /// card honest about what is actually executing underneath.
    static func harness(for runtime: String?) -> HarnessID {
        switch runtime?.lowercased() {
        case "codex": return .codexCLI
        case "claude": return .claudeCode
        case "cursor": return .cursorComposer
        default: return .buzzAgent
        }
    }

    /// The runtime shown beside the agent name, e.g. `Buzz · Codex`.
    static func runtimeLabel(for runtime: String?) -> String {
        let harness = harness(for: runtime)
        return harness == .buzzAgent ? "Buzz" : "Buzz · \(harness.displayName)"
    }

    static func modelIdentity(
        definition: BuzzAgentDefinition,
        observedAt: Date
    ) -> ModelIdentity? {
        guard let model = definition.model?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !model.isEmpty else {
            return nil
        }
        return ModelIdentity(
            identifier: model,
            displayName: compactModelName(model),
            provenance: .localSessionMetadata,
            observedAt: observedAt
        )
    }

    /// Buzz stores fully-qualified model ids such as
    /// `accounts/fireworks/models/kimi-k3` and `deepseek-ai/deepseek-v4-pro`.
    /// The trailing segment is the part worth the menu-bar width.
    static func compactModelName(_ identifier: String) -> String {
        identifier.split(separator: "/").last.map(String.init) ?? identifier
    }

    /// The state for one definition.
    ///
    /// Only a pid-verified agent is `working`. A stopped agent that exited
    /// non-zero is reported as `failed` — Buzz records the exit code, so this is
    /// observed rather than inferred.
    static func state(
        definition: BuzzAgentDefinition,
        livePIDs: Set<Int>
    ) -> AgentState {
        if isWorking(definition: definition, livePIDs: livePIDs) {
            return .working
        }
        if let exitCode = definition.lastExitCode, exitCode != 0 {
            return .failed
        }
        return definition.startedAt == nil ? .inactive : .completed
    }

    /// Builds a session for one agent, or `nil` when it should not appear.
    ///
    /// Agents that have never run are dropped entirely: Buzz keeps dozens of
    /// configured agents, and listing every one of them would bury the handful
    /// that are actually doing something.
    static func session(
        definition: BuzzAgentDefinition,
        livePIDs: Set<Int>,
        observedAt: Date
    ) -> AgentSession? {
        let state = state(definition: definition, livePIDs: livePIDs)
        guard state != .inactive else { return nil }

        return AgentSession(
            id: SessionID("buzz:\(definition.slug)"),
            provider: .buzz,
            harness: harness(for: definition.runtime),
            displayName: definition.label,
            projectName: runtimeLabel(for: definition.runtime),
            workingDirectory: nil,
            parentID: nil,
            model: modelIdentity(definition: definition, observedAt: observedAt),
            state: state,
            currentActivity: nil,
            startedAt: definition.startedAt,
            updatedAt: definition.stoppedAt ?? definition.startedAt ?? observedAt,
            source: SourceProvenance(
                confidence: .exact,
                integration: .buzzLocalAgents,
                observedAt: observedAt
            )
        )
    }

    /// Every session worth showing, working ones first.
    static func sessions(
        definitions: [BuzzAgentDefinition],
        livePIDs: Set<Int>,
        observedAt: Date
    ) -> [AgentSession] {
        definitions
            .compactMap { session(definition: $0, livePIDs: livePIDs, observedAt: observedAt) }
            .sorted { lhs, rhs in
                if lhs.state.isWorking != rhs.state.isWorking {
                    return lhs.state.isWorking
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.displayName < rhs.displayName
            }
    }
}
