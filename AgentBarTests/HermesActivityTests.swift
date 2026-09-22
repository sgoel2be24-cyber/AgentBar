import XCTest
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
