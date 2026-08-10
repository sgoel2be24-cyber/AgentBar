import Foundation

enum BuzzObserverSettings {
    /// Reading Buzz's registry needs no new permission and carries no
    /// conversation content, so it is opt-out rather than opt-in.
    static let enabledKey = "buzzAgentObserverEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }
}

/// Publishes the Buzz agents that are actually running.
///
/// Buzz keeps dozens of configured agents and can run several at once, so the
/// value here is answering *which* of them are live — the registry alone cannot,
/// because it marks every configured agent active.
@MainActor
final class BuzzAgentObserver {
    private let coordinator: AgentBarStateCoordinator
    private let scanner: BuzzAgentScanner
    private var monitoringTask: Task<Void, Never>?

    /// A JSON read plus a handful of `kill(pid, 0)` probes — cheap enough to run
    /// often, and agents start and stop on human timescales.
    static let pollInterval = Duration.seconds(2)

    init(
        coordinator: AgentBarStateCoordinator,
        scanner: BuzzAgentScanner = BuzzAgentScanner()
    ) {
        self.coordinator = coordinator
        self.scanner = scanner
    }

    func start() {
        guard monitoringTask == nil else { return }
        monitoringTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let events = await scanner.scan(at: Date())
                if !events.isEmpty {
                    await coordinator.ingest(events)
                }
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    func refreshNow() async {
        let events = await scanner.scan(at: Date())
        if !events.isEmpty {
            await coordinator.ingest(events)
        }
    }
}

extension BuzzAgentObserver: ManualRefreshSource {
    func performManualRefresh() async -> [ManualRefreshOutcome] {
        await refreshNow()
        return [ManualRefreshOutcome(target: "Buzz agents", succeeded: true)]
    }
}

actor BuzzAgentScanner {
    private let reader: BuzzAgentReader

    init(reader: BuzzAgentReader = BuzzAgentReader()) {
        self.reader = reader
    }

    func scan(at now: Date) -> [AgentEvent] {
        let (definitions, livePIDs) = reader.read()
        return BuzzAgentMapper
            .sessions(definitions: definitions, livePIDs: livePIDs, observedAt: now)
            .map { Self.event(for: $0, at: now) }
    }

    /// The event identity folds in the state and pid-derived liveness, so an
    /// unchanged agent produces an event the reducer recognises as a repeat.
    static func event(for session: AgentSession, at now: Date) -> AgentEvent {
        let model = session.model?.identifier ?? "unknown"
        let identity = [
            session.id.rawValue,
            session.state.rawValue,
            model,
            String(Int64(session.updatedAt.timeIntervalSince1970))
        ].joined(separator: ".")
        return AgentEvent(
            id: EventID("\(IntegrationID.buzzLocalAgents.rawValue).\(identity)"),
            integration: .buzzLocalAgents,
            occurredAt: session.updatedAt,
            payload: .sessionObserved(session)
        )
    }
}
