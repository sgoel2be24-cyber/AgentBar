import Foundation

enum AntigravityObserverSettings {
    /// Reading Antigravity's conversation databases needs no new permission and
    /// carries no conversation content, so it is opt-out rather than opt-in.
    static let enabledKey = "antigravityObserverEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }
}

/// Publishes the Antigravity conversations that are currently working.
@MainActor
final class AntigravityActivityObserver {
    private let coordinator: AgentBarStateCoordinator
    private let scanner: AntigravityActivityScanner
    private let service: AntigravityLocalService
    private var monitoringTask: Task<Void, Never>?
    private var lastQuotaRefreshAt = Date.distantPast

    static let pollInterval = Duration.seconds(2)
    /// The RPC shells out for discovery, so it runs far less often than the
    /// local conversation read.
    static let quotaRefreshInterval: TimeInterval = 120

    init(
        coordinator: AgentBarStateCoordinator,
        scanner: AntigravityActivityScanner = AntigravityActivityScanner(),
        service: AntigravityLocalService = AntigravityLocalService()
    ) {
        self.coordinator = coordinator
        self.scanner = scanner
        self.service = service
    }

    func start() {
        guard monitoringTask == nil else { return }
        monitoringTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await pollOnce()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
    }

    func refreshNow() async {
        await pollOnce(forceQuota: true)
    }

    private func pollOnce(forceQuota: Bool = false) async {
        let now = Date()
        let events = await scanner.scan(at: now)
        if !events.isEmpty {
            await coordinator.ingest(events)
        }

        guard forceQuota
            || now.timeIntervalSince(lastQuotaRefreshAt) >= Self.quotaRefreshInterval else {
            return
        }
        lastQuotaRefreshAt = now

        // Silent on failure: Antigravity simply may not be running, and a
        // missing snapshot is not something the user can act on.
        guard let snapshot = await service.fetchQuotaSnapshot(at: now) else { return }
        await coordinator.ingest(
            AgentEvent(
                id: EventID(
                    "\(IntegrationID.antigravityLocalService.rawValue).quota."
                        + String(Int64(now.timeIntervalSince1970))
                ),
                integration: .antigravityLocalService,
                occurredAt: now,
                payload: .quotaObserved(snapshot)
            )
        )
    }
}

extension AntigravityActivityObserver: ManualRefreshSource {
    func performManualRefresh() async -> [ManualRefreshOutcome] {
        await refreshNow()
        return [ManualRefreshOutcome(target: "Antigravity activity", succeeded: true)]
    }
}

actor AntigravityActivityScanner {
    private let reader: AntigravityConversationReader
    /// Step counts between polls; growth identifies a working conversation.
    private var tracker = AgentActivityTracker()
    private let recencyWindow: TimeInterval

    init(
        reader: AntigravityConversationReader = AntigravityConversationReader(),
        recencyWindow: TimeInterval = 24 * 60 * 60
    ) {
        self.reader = reader
        self.recencyWindow = recencyWindow
    }

    func scan(at now: Date) -> [AgentEvent] {
        let cutoff = now.addingTimeInterval(-recencyWindow)
        let conversations = reader.read()
        let counts = Dictionary(
            conversations.map { ($0.id, $0.stepCount) },
            uniquingKeysWith: { first, _ in first }
        )
        let streaming = tracker.update(counts: counts, at: now)

        return conversations
            .compactMap { conversation in
                AntigravitySessionMapper.session(
                    conversation: conversation,
                    isStreaming: streaming.contains(conversation.id),
                    lastActivityAt: tracker.lastActivityAt(for: conversation.id),
                    observedAt: now
                )
            }
            .filter { $0.updatedAt >= cutoff }
            .sorted { $0.updatedAt < $1.updatedAt }
            .map(Self.event(for:))
    }

    static func event(for session: AgentSession) -> AgentEvent {
        let identity = [
            session.id.rawValue,
            session.state.rawValue,
            String(Int64(session.updatedAt.timeIntervalSince1970 * 1_000))
        ].joined(separator: ".")
        return AgentEvent(
            id: EventID("\(session.source.integration.rawValue).\(identity)"),
            integration: session.source.integration,
            occurredAt: session.updatedAt,
            payload: .sessionObserved(session)
        )
    }
}
