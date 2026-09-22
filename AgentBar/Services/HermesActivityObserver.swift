import Foundation
import Darwin

/// Hermes owns these leases. They prove an open session, not an active turn.
/// Only identity and process metadata are decoded; conversation content is ignored.
struct HermesSessionLease: Decodable, Sendable {
    let lease_id: String
    let session_id: String
    let pid: Int
    let started_at: Double?
    let process_start_time: Double?
    let surface: String?
}

struct HermesSessionRegistry: Decodable {
    let entries: [HermesSessionLease]

    init(from decoder: Decoder) throws {
        if let container = try? decoder.container(keyedBy: CodingKeys.self) {
            entries = try container.decode([HermesSessionLease].self, forKey: .entries)
        } else {
            entries = try decoder.singleValueContainer().decode([HermesSessionLease].self)
        }
    }
    private enum CodingKeys: String, CodingKey { case entries }
}

enum HermesObserverSettings {
    static let enabledKey = "hermesSessionsEnabled"
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: enabledKey) == nil || defaults.bool(forKey: enabledKey)
    }
}

actor HermesActivityScanner {
    let registryURL: URL
    private let isAlive: @Sendable (HermesSessionLease) -> Bool
    private(set) var readFailed = false
    private var known: [SessionID: AgentSession] = [:]

    init(registryURL: URL? = nil,
         isAlive: @escaping @Sendable (HermesSessionLease) -> Bool = HermesActivityScanner.processIsAlive) {
        let home = ProcessInfo.processInfo.environment["HERMES_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes")
        self.registryURL = registryURL ?? home.appendingPathComponent("runtime/active_sessions.json")
        self.isAlive = isAlive
    }

    nonisolated static func processIsAlive(_ lease: HermesSessionLease) -> Bool {
        guard lease.pid > 0, lease.pid <= Int(Int32.max) else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(Int32(lease.pid), PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        // PID reuse must not resurrect an old Hermes lease as another process.
        if let expected = lease.process_start_time {
            let actual = Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
            return abs(actual - expected) < 1
        }
        return true
    }

    func scan(at now: Date) -> [AgentEvent] {
        readFailed = false
        let leases: [HermesSessionLease]
        if !FileManager.default.fileExists(atPath: registryURL.path) {
            leases = []
        } else {
            // A transient read/decode failure is not evidence that sessions closed.
            guard let data = try? Data(contentsOf: registryURL),
                  let registry = try? JSONDecoder().decode(HermesSessionRegistry.self, from: data) else { readFailed = true; return [] }
            leases = registry.entries
        }
        var current: [SessionID: AgentSession] = [:]
        var events: [AgentEvent] = []
        for lease in leases where !lease.session_id.isEmpty && !lease.lease_id.isEmpty && isAlive(lease) {
            let id = SessionID("hermes.\(lease.lease_id)")
            let session = known[id] ?? AgentSession(
                id: id, provider: .hermes, harness: .hermes,
                displayName: "Hermes",
                state: .inactive,
                currentActivity: "Open session · turn activity unavailable",
                startedAt: lease.started_at.map(Date.init(timeIntervalSince1970:)),
                updatedAt: now,
                source: SourceProvenance(confidence: .estimated, integration: .hermesLocalSessions, observedAt: now)
            )
            current[id] = session
            if known[id] == nil { events.append(Self.event(session, at: now)) }
        }
        for (id, previous) in known where current[id] == nil {
            var ended = previous
            ended.state = .disconnected
            ended.currentActivity = nil
            ended.updatedAt = now
            ended.source = SourceProvenance(confidence: .estimated, integration: .hermesLocalSessions, observedAt: now)
            events.append(Self.event(ended, at: now))
        }
        known = current
        return events
    }

    func closeAll(at now: Date) -> [AgentEvent] {
        let events = known.values.map { previous in
            var ended = previous
            ended.state = .disconnected
            ended.currentActivity = nil
            ended.updatedAt = now
            return Self.event(ended, at: now)
        }
        known.removeAll()
        return events
    }

    private static func event(_ session: AgentSession, at now: Date) -> AgentEvent {
        AgentEvent(id: EventID("hermes.\(session.id.rawValue).\(session.state.rawValue).\(now.timeIntervalSince1970)"),
                   integration: .hermesLocalSessions, occurredAt: now, payload: .sessionObserved(session))
    }
}

@MainActor
final class HermesActivityObserver: ManualRefreshSource {
    private let coordinator: AgentBarStateCoordinator
    private let scanner: HermesActivityScanner
    private var task: Task<Void, Never>?

    init(coordinator: AgentBarStateCoordinator, scanner: HermesActivityScanner = HermesActivityScanner()) {
        self.coordinator = coordinator
        self.scanner = scanner
    }

    func start() {
        guard task == nil else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refreshNow()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func stop() {
        let previous = task
        previous?.cancel()
        task = nil
        Task { [weak self] in
            await previous?.value
            guard let self, self.task == nil else { return }
            let events = await self.scanner.closeAll(at: Date())
            if !events.isEmpty { await self.coordinator.ingest(events) }
        }
    }

    private func refreshNow() async {
        let events = await scanner.scan(at: Date())
        if !events.isEmpty { await coordinator.ingest(events) }
    }

    func performManualRefresh() async -> [ManualRefreshOutcome] {
        guard HermesObserverSettings.isEnabled() else { return [] }
        await refreshNow()
        return [ManualRefreshOutcome(target: "Hermes sessions", succeeded: !(await scanner.readFailed))]
    }
}
