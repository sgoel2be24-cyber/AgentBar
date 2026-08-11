import Foundation

/// Polls Cursor's local editor store and publishes observed sessions.
///
/// Mirrors ``DesktopAgentActivityObserver``: an actor does the IO, a `@MainActor`
/// class owns the polling task and feeds the coordinator. Cursor's store is a
/// SQLite file rather than an append-only journal, so it is polled on a longer
/// interval than the JSONL scanners — a query costs more than a tail read, and
/// composer state does not change on a sub-second cadence.
@MainActor
final class CursorDesktopActivityObserver {
    private let coordinator: AgentBarStateCoordinator
    private let scanner: CursorDesktopActivityScanner
    private let quotaProvider: CursorUsageProvider
    private var monitoringTask: Task<Void, Never>?
    private var lastQuotaRefreshAt = Date.distantPast

    /// Long enough to stay cheap beside a running editor, short enough that a
    /// composer that starts generating shows up promptly.
    static let pollInterval = Duration.seconds(2)
    /// The account endpoint is a network call, so it runs on its own much
    /// slower cadence than the local store read.
    static let quotaRefreshInterval: TimeInterval = 120

    init(
        coordinator: AgentBarStateCoordinator,
        scanner: CursorDesktopActivityScanner = CursorDesktopActivityScanner(),
        quotaProvider: CursorUsageProvider = CursorUsageProvider()
    ) {
        self.coordinator = coordinator
        self.scanner = scanner
        self.quotaProvider = quotaProvider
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
        await ingestQuotaSnapshot(at: now)
    }

    /// A quota fetch failure is silent here on purpose: the legacy provider row
    /// still carries the last known values, and the footer already reports
    /// refresh failures. Publishing an unavailable snapshot on every transient
    /// network blip would flap the row between real numbers and `Unavailable`.
    private func ingestQuotaSnapshot(at now: Date) async {
        guard let snapshot = try? await quotaProvider.fetchQuotaSnapshot(at: now) else {
            return
        }
        await coordinator.ingest(
            AgentEvent(
                id: EventID(
                    "\(IntegrationID.cursorAccount.rawValue).quota."
                        + String(Int64(now.timeIntervalSince1970))
                ),
                integration: .cursorAccount,
                occurredAt: now,
                payload: .quotaObserved(snapshot)
            )
        )
    }
}

extension CursorDesktopActivityObserver: ManualRefreshSource {
    /// Reading a local database cannot fail in a way the user can act on; an
    /// empty read simply means Cursor has no recent composers.
    func performManualRefresh() async -> [ManualRefreshOutcome] {
        await refreshNow()
        return [ManualRefreshOutcome(target: "Cursor activity", succeeded: true)]
    }
}

/// Does the actual store read, off the main actor.
actor CursorDesktopActivityScanner {
    private let reader: CursorLocalSessionReader
    /// Holds the per-composer row counts between polls; growth is what tells us
    /// a composer is streaming.
    private var tracker = CursorActivityTracker()
    /// Sessions older than this are not republished; they already live in
    /// `Recently active` and re-emitting them on every poll is pure churn.
    private let recencyWindow: TimeInterval

    init(
        reader: CursorLocalSessionReader = CursorLocalSessionReader(),
        recencyWindow: TimeInterval = 24 * 60 * 60
    ) {
        self.reader = reader
        self.recencyWindow = recencyWindow
    }

    func scan(at now: Date) -> [AgentEvent] {
        let cutoff = now.addingTimeInterval(-recencyWindow)
        let streaming = tracker.update(counts: reader.readBubbleCounts(), at: now)
        return reader.readComposers()
            .compactMap { header, metadata in
                CursorSessionMapper.session(
                    metadata: metadata,
                    header: header,
                    isStreaming: streaming.contains(header.composerId),
                    lastActivityAt: tracker.lastActivityAt(for: header.composerId),
                    observedAt: now
                )
            }
            .filter { $0.updatedAt >= cutoff }
            .sorted { $0.updatedAt < $1.updatedAt }
            .map(Self.event(for:))
    }

    /// Same identity scheme the desktop scanner uses: the event ID folds in
    /// every field that can change, so an unchanged composer produces an event
    /// the reducer can recognise as a repeat.
    static func event(for session: AgentSession) -> AgentEvent {
        let model = session.model?.identifier ?? "unknown"
        let variant = session.model?.reasoningEffortOrVariant ?? "default"
        let identity = [
            session.id.rawValue,
            session.state.rawValue,
            model,
            variant,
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
