import Foundation

/// Read-only Codex integration. Exact quota comes from account/rateLimits/read;
/// thread/list contributes recent metadata and only the status visible to this
/// specific App Server process. It never reads prompt previews or guesses a model.
@MainActor
final class CodexAppServerObserver: ManualRefreshSource {
    private let coordinator: AgentBarStateCoordinator
    private let defaults: UserDefaults
    private let now: @Sendable () -> Date
    private var client: CodexAppServerClient?
    private var selectedBinary: URL?
    private var monitoringTask: Task<Void, Never>?

    init(
        coordinator: AgentBarStateCoordinator,
        defaults: UserDefaults = .standard,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.coordinator = coordinator
        self.defaults = defaults
        self.now = now
    }

    var isMonitoring: Bool {
        monitoringTask != nil
    }

    func start() {
        guard monitoringTask == nil else { return }
        monitoringTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(
                    nanoseconds: UInt64(CodexObserverSettings.refreshSeconds * 1_000_000_000)
                )
            }
        }
    }

    func stop() {
        monitoringTask?.cancel()
        monitoringTask = nil
        let client = self.client
        self.client = nil
        selectedBinary = nil
        Task { await client?.stop() }
    }

    /// Returns `true` when this pass published an exact quota snapshot.
    @discardableResult
    func refresh() async -> Bool {
        let observedAt = now()
        guard let binaryURL = CodexRuntimeDiscovery.selectedBinary(defaults: defaults) else {
            await publishUnavailable(
                binaryURL: nil,
                reason: "No executable Codex CLI was found.",
                at: observedAt
            )
            return false
        }

        if selectedBinary != binaryURL || client == nil {
            await client?.stop()
            selectedBinary = binaryURL
            client = CodexAppServerClient(binaryURL: binaryURL)
        }
        guard let client else { return false }

        do {
            async let quotaValue = client.request(method: "account/rateLimits/read")
            async let threadsValue = client.request(
                method: "thread/list",
                params: .object([
                    "limit": .number(Double(CodexObserverSettings.recentThreadLimit)),
                    "sortKey": .string("updated_at"),
                    "sortDirection": .string("desc"),
                    "useStateDbOnly": .bool(true),
                    "sourceKinds": .array([
                        "cli", "vscode", "exec", "appServer", "subAgent",
                        "subAgentReview", "subAgentCompact", "subAgentThreadSpawn",
                        "subAgentOther", "unknown"
                    ].map(CodexJSONValue.string))
                ])
            )

            let (rawQuota, rawThreads) = try await (quotaValue, threadsValue)
            let quota = try CodexWireCodec.decodeResult(CodexRateLimitsResult.self, from: rawQuota)
            let threads = try CodexWireCodec.decodeResult(CodexThreadListResult.self, from: rawThreads)
            guard let initializeResult = await client.initializeResult else {
                throw CodexAppServerClientError.malformedResponse
            }

            var events = CodexAppServerMapper.sessionEvents(from: threads.data, observedAt: observedAt)
            let quotaSnapshot = CodexAppServerMapper.quotaSnapshot(from: quota, observedAt: observedAt)
            events.append(
                AgentEvent(
                    id: EventID("codex-appserver.quota.\(observedAt.timeIntervalSince1970)"),
                    integration: .codexAppServer,
                    occurredAt: observedAt,
                    payload: .quotaObserved(quotaSnapshot)
                )
            )
            let health = CodexAppServerMapper.health(
                binaryURL: binaryURL,
                initializeResult: initializeResult,
                threads: threads.data,
                observedAt: observedAt
            )
            events.append(
                AgentEvent(
                    id: EventID("codex-appserver.health.\(observedAt.timeIntervalSince1970)"),
                    integration: .codexAppServer,
                    occurredAt: observedAt,
                    payload: .integrationHealthChanged(health)
                )
            )
            await coordinator.ingest(events)
            return true
        } catch {
            await client.stop()
            self.client = nil
            await publishUnavailable(
                binaryURL: binaryURL,
                reason: error.localizedDescription,
                at: observedAt
            )
            return false
        }
    }

    /// Exact Codex limits refresh on demand only while the read-only App Server
    /// integration is switched on; a disabled integration reports nothing rather
    /// than a failure the user cannot act on.
    func performManualRefresh() async -> [ManualRefreshOutcome] {
        guard isMonitoring else { return [] }
        let succeeded = await refresh()
        return [ManualRefreshOutcome(target: "Codex exact limits", succeeded: succeeded)]
    }

    private func publishUnavailable(binaryURL: URL?, reason: String, at observedAt: Date) async {
        let health = CodexAppServerMapper.unavailableHealth(
            binaryURL: binaryURL,
            reason: reason,
            observedAt: observedAt
        )
        await coordinator.ingest(
            AgentEvent(
                id: EventID("codex-appserver.unavailable.\(observedAt.timeIntervalSince1970)"),
                integration: .codexAppServer,
                occurredAt: observedAt,
                payload: .integrationHealthChanged(health)
            )
        )
    }
}

