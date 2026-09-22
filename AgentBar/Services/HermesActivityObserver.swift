import Foundation
import Darwin
import AppKit
import SQLite3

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


struct HermesSessionMetadata: Hashable, Sendable {
    let id: String
    let source: String
    let model: String
    let inputTokens: Int
    let outputTokens: Int
    let messages: Int
    let tools: Int
    let updatedAt: Date
    let working: Bool

    var usageSummary: String {
        "\(inputTokens.formatted()) in · \(outputTokens.formatted()) out · \(messages) messages · \(tools) tool calls"
    }
    var modelName: String { model.split(separator: "/").last.map(String.init) ?? model }
}

struct HermesOverview: Hashable, Sendable {
    var desktopRunning: Bool
    var latest: HermesSessionMetadata?
    var isStale: Bool = false
}

/// Opens Hermes' database read-only and selects only model/count metadata.
/// Prompts, messages, titles, credentials and model configuration are never read.
enum HermesMetadataReader {
    static func read(_ url: URL, at now: Date) throws -> [HermesSessionMetadata] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            throw CocoaError(.fileReadUnknown)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        let sql = """
        SELECT s.id, s.source, COALESCE(s.model,''),
               COALESCE(s.input_tokens,0), COALESCE(s.output_tokens,0),
               COALESCE(s.message_count,0), COALESCE(s.tool_call_count,0),
               COALESCE(s.last_activity_at,s.started_at,0),
               EXISTS(SELECT 1 FROM session_turn_leases t
                      WHERE t.conversation_id=s.id AND t.expires_at>?)
        FROM sessions s WHERE COALESCE(s.hidden,0)=0 AND COALESCE(s.archived,0)=0
        ORDER BY COALESCE(s.last_activity_at,s.started_at,0) DESC LIMIT 100
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw CocoaError(.fileReadCorruptFile)
        }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, now.timeIntervalSince1970)
        func string(_ index: Int32) -> String {
            sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
        }
        var rows: [HermesSessionMetadata] = []
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            rows.append(HermesSessionMetadata(
                id: string(0), source: string(1), model: string(2),
                inputTokens: Int(sqlite3_column_int64(statement,3)),
                outputTokens: Int(sqlite3_column_int64(statement,4)),
                messages: Int(sqlite3_column_int64(statement,5)),
                tools: Int(sqlite3_column_int64(statement,6)),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement,7)),
                working: sqlite3_column_int(statement,8) != 0))
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { throw CocoaError(.fileReadUnknown) }
        return rows
    }
}

actor HermesActivityScanner {
    let registryURL: URL
    let databaseURL: URL
    private var overview: HermesOverview?
    private let isAlive: @Sendable (HermesSessionLease) -> Bool
    private(set) var readFailed = false
    private var known: [SessionID: AgentSession] = [:]

    init(registryURL: URL? = nil, databaseURL: URL? = nil,
         isAlive: @escaping @Sendable (HermesSessionLease) -> Bool = HermesActivityScanner.processIsAlive) {
        let home = ProcessInfo.processInfo.environment["HERMES_HOME"]
            .map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".hermes")
        self.registryURL = registryURL ?? home.appendingPathComponent("runtime/active_sessions.json")
        self.databaseURL = databaseURL ?? self.registryURL.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("state.db")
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

    func scan(at now: Date, desktopRunning: Bool = false, desktopInstalled: Bool = false) -> [AgentEvent] {
        readFailed = false
        var events: [AgentEvent] = []
        var metadata: [HermesSessionMetadata] = []
        let databaseExists = FileManager.default.fileExists(atPath: databaseURL.path)
        if databaseExists {
            do { metadata = try HermesMetadataReader.read(databaseURL, at: now) }
            catch { readFailed = true }
        }
        var nextOverview: HermesOverview?
        if databaseExists || desktopInstalled || desktopRunning {
            nextOverview = HermesOverview(desktopRunning: desktopRunning,
                latest: readFailed ? overview?.latest : metadata.first { $0.source == "desktop" },
                isStale: readFailed)
        }
        if nextOverview != overview {
            overview = nextOverview
            events.append(AgentEvent(id: EventID("hermes.overview.\(now.timeIntervalSince1970)"),
                integration: .hermesLocalSessions, occurredAt: now, payload: .hermesOverviewObserved(nextOverview)))
        }
        let leases: [HermesSessionLease]
        if !FileManager.default.fileExists(atPath: registryURL.path) {
            leases = []
        } else {
            // A transient read/decode failure is not evidence that sessions closed.
            guard let data = try? Data(contentsOf: registryURL),
                  let registry = try? JSONDecoder().decode(HermesSessionRegistry.self, from: data) else { readFailed = true; return events }
            leases = registry.entries
        }
        var current: [SessionID: AgentSession] = [:]
        for lease in leases where !lease.session_id.isEmpty && !lease.lease_id.isEmpty && isAlive(lease) {
            let id = SessionID("hermes.\(lease.lease_id)")
            var session = known[id] ?? AgentSession(
                id: id, provider: .hermes, harness: .hermes,
                displayName: "Hermes",
                state: .inactive,
                currentActivity: "Open session · turn activity unavailable",
                startedAt: lease.started_at.map(Date.init(timeIntervalSince1970:)),
                updatedAt: now,
                source: SourceProvenance(confidence: .estimated, integration: .hermesLocalSessions, observedAt: now)
            )
            session.state = .inactive
            if let detail = metadata.first(where: { $0.id == lease.session_id }) {
                session.state = detail.working ? .working : .inactive
                session.currentActivity = detail.usageSummary
                session.model = detail.model.isEmpty ? nil : ModelIdentity(
                    identifier: detail.model, displayName: detail.modelName,
                    provenance: .localSessionMetadata, observedAt: detail.updatedAt)
                session.updatedAt = detail.updatedAt
            } else if readFailed {
                session.state = .inactive
                session.currentActivity = "Session details temporarily unavailable"
            }
            current[id] = session
            if known[id] != session { events.append(Self.event(session, at: now)) }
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
        var events = known.values.map { previous in
            var ended = previous
            ended.state = .disconnected
            ended.currentActivity = nil
            ended.updatedAt = now
            return Self.event(ended, at: now)
        }
        if overview != nil {
            events.append(AgentEvent(id: EventID("hermes.overview.closed.\(now.timeIntervalSince1970)"),
                integration: .hermesLocalSessions, occurredAt: now, payload: .hermesOverviewObserved(nil)))
            overview = nil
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
        let running = !NSRunningApplication.runningApplications(withBundleIdentifier: "com.nousresearch.hermes.setup").isEmpty
        let installed = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.nousresearch.hermes.setup") != nil
        let events = await scanner.scan(at: Date(), desktopRunning: running, desktopInstalled: installed)
        if !events.isEmpty { await coordinator.ingest(events) }
    }

    func performManualRefresh() async -> [ManualRefreshOutcome] {
        guard HermesObserverSettings.isEnabled() else { return [] }
        await refreshNow()
        return [ManualRefreshOutcome(target: "Hermes sessions", succeeded: !(await scanner.readFailed))]
    }
}
