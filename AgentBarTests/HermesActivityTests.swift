import XCTest
import SQLite3
@testable import AgentBar

final class HermesActivityTests: XCTestCase {
    private func registry(_ body: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("active_sessions.json")
        try Data(body.utf8).write(to: url)
        return url
    }

    private let entry = #"{"lease_id":"lease-1","session_id":"s1","pid":123,"started_at":1800000000,"surface":"cli","metadata":{"prompt":"must never be decoded"}}"#

    func testLiveLeaseIsOpenNotWorkingAndIsDeduplicated() async throws {
        let url = try registry("{\"entries\":[\(entry)]}")
        let scanner = HermesActivityScanner(registryURL: url, isAlive: { _ in true })
        let now = Date()
        let events = await scanner.scan(at: now)
        XCTAssertEqual(events.count, 1)
        guard case .sessionObserved(let session) = events.first?.payload else { return XCTFail("Missing session") }
        XCTAssertEqual(session.provider, .hermes)
        XCTAssertEqual(session.state, .inactive)
        XCTAssertFalse(session.state.isWorking)
        XCTAssertNil(session.model)
        let repeated = await scanner.scan(at: now.addingTimeInterval(2))
        XCTAssertTrue(repeated.isEmpty)
        await MainActor.run {
            let store = AgentSessionStore(sessions: [session])
            XCTAssertEqual(store.openSessions.count, 1)
            XCTAssertTrue(store.recentSessions.isEmpty)
            XCTAssertTrue(store.workingSessions.isEmpty)
            XCTAssertFalse(store.isEmpty)
        }
    }

    func testRemovedLeaseDisconnectsOnce() async throws {
        let url = try registry("[\(entry)]")
        let scanner = HermesActivityScanner(registryURL: url, isAlive: { _ in true })
        _ = await scanner.scan(at: Date())
        try Data(#"{"entries":[]}"#.utf8).write(to: url)
        let events = await scanner.scan(at: Date())
        guard case .sessionObserved(let session) = events.first?.payload else { return XCTFail("Missing disconnect") }
        XCTAssertEqual(session.state, .disconnected)
        let repeated = await scanner.scan(at: Date())
        XCTAssertTrue(repeated.isEmpty)
    }

    func testDeadLeaseIsNotShown() async throws {
        let url = try registry("{\"entries\":[\(entry)]}")
        let scanner = HermesActivityScanner(registryURL: url, isAlive: { _ in false })
        let events = await scanner.scan(at: Date())
        XCTAssertTrue(events.isEmpty)
    }

    func testTransientCorruptionDoesNotCloseAnOpenSession() async throws {
        let url = try registry("[\(entry)]")
        let scanner = HermesActivityScanner(registryURL: url, isAlive: { _ in true })
        _ = await scanner.scan(at: Date())
        try Data("{".utf8).write(to: url)
        let events = await scanner.scan(at: Date())
        XCTAssertTrue(events.isEmpty)
        try Data("[]".utf8).write(to: url)
        let closed = await scanner.scan(at: Date())
        XCTAssertEqual(closed.count, 1)
    }

    private func database(beside registryURL: URL) throws -> URL {
        let url = registryURL.deletingLastPathComponent().appendingPathComponent("state.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path, &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        let sql = """
        CREATE TABLE sessions(id TEXT, source TEXT, model TEXT, input_tokens INTEGER,
        output_tokens INTEGER, message_count INTEGER, tool_call_count INTEGER,
        last_activity_at REAL, started_at REAL, hidden INTEGER, archived INTEGER);
        CREATE TABLE session_turn_leases(conversation_id TEXT, expires_at REAL);
        INSERT INTO sessions VALUES('s1','desktop','accounts/fireworks/routers/kimi-k3-fast',
        13775,35,2,0,100,90,0,0);
        INSERT INTO session_turn_leases VALUES('s1',200);
        """
        XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        return url
    }

    func testDesktopOverviewExistsWithoutCommandOrLease() async throws {
        let url = try registry("[]")
        let db = try database(beside: url)
        let scanner = HermesActivityScanner(registryURL: url, databaseURL: db, isAlive: { _ in false })
        let events = await scanner.scan(at: Date(timeIntervalSince1970: 300), desktopRunning: true)
        guard case .hermesOverviewObserved(let overview) = events.first?.payload else {
            return XCTFail("Missing persistent Hermes overview")
        }
        XCTAssertEqual(overview?.latest?.modelName, "kimi-k3-fast")
        XCTAssertEqual(overview?.latest?.inputTokens, 13775)
        XCTAssertEqual(overview?.latest?.outputTokens, 35)
        XCTAssertEqual(overview?.latest?.working, false)
        XCTAssertEqual(overview?.desktopRunning, true)
        let closed = await scanner.scan(at: Date(timeIntervalSince1970: 301), desktopRunning: false)
        guard case .hermesOverviewObserved(let saved) = closed.first?.payload else { return XCTFail() }
        XCTAssertNotNil(saved?.latest)
        XCTAssertEqual(saved?.desktopRunning, false)
    }

    func testSessionDetailsUpdateAndExpiredTurnReturnsToOpen() async throws {
        let url = try registry("[\(entry)]")
        let db = try database(beside: url)
        let scanner = HermesActivityScanner(registryURL: url, databaseURL: db, isAlive: { _ in true })
        let active = await scanner.scan(at: Date(timeIntervalSince1970: 150))
        let sessions = active.compactMap { event -> AgentSession? in
            if case .sessionObserved(let session) = event.payload { return session }; return nil
        }
        XCTAssertEqual(sessions.first?.state, .working)
        XCTAssertEqual(sessions.first?.model?.displayName, "kimi-k3-fast")
        XCTAssertTrue(sessions.first?.currentActivity?.contains("13,775") == true)
        let idle = await scanner.scan(at: Date(timeIntervalSince1970: 201))
        let idleSessions = idle.compactMap { event -> AgentSession? in
            if case .sessionObserved(let session) = event.payload { return session }; return nil
        }
        XCTAssertEqual(idleSessions.first?.state, .inactive)
        let repeated = await scanner.scan(at: Date(timeIntervalSince1970: 202))
        XCTAssertTrue(repeated.isEmpty)
    }

    func testCorruptDatabasePreservesOverviewAsStale() async throws {
        let url = try registry("[]")
        let db = try database(beside: url)
        let scanner = HermesActivityScanner(registryURL: url, databaseURL: db)
        _ = await scanner.scan(at: Date())
        try Data("corrupted".utf8).write(to: db)
        let events = await scanner.scan(at: Date())
        guard case .hermesOverviewObserved(let overview) = events.first?.payload else { return XCTFail() }
        XCTAssertEqual(overview?.isStale, true)
        XCTAssertEqual(overview?.latest?.modelName, "kimi-k3-fast")
    }

    func testRejectsReusedPIDAndInvalidPID() throws {
        let raw = """
        {"lease_id":"l","session_id":"s","pid":\(ProcessInfo.processInfo.processIdentifier),"process_start_time":1}
        """
        let lease = try JSONDecoder().decode(HermesSessionLease.self, from: Data(raw.utf8))
        XCTAssertFalse(HermesActivityScanner.processIsAlive(lease))
        let invalid = try JSONDecoder().decode(HermesSessionLease.self, from: Data(raw.replacingOccurrences(of: "\(ProcessInfo.processInfo.processIdentifier)", with: "-1").utf8))
        XCTAssertFalse(HermesActivityScanner.processIsAlive(invalid))
    }
}
