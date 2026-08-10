import XCTest
@testable import AgentBar

/// Exercises the reader against the real Cursor store when one is installed.
///
/// Cursor owns this schema, so the value of this test is early warning: if a
/// Cursor update renames `composerHeaders`, `cursorDiskKV`, or the
/// `composerData:` key prefix, this fails while the app still degrades to "no
/// Cursor sessions" rather than breaking.
///
/// Skipped rather than failed when Cursor is not installed, so the suite stays
/// green on a machine without it.
final class CursorLocalSessionReaderTests: XCTestCase {

    private func liveReader() throws -> CursorLocalSessionReader {
        let reader = CursorLocalSessionReader()
        try XCTSkipUnless(
            reader.isAvailable,
            "Cursor is not installed at \(reader.databasePath)"
        )
        return reader
    }

    func testMissingStoreReadsAsEmptyRatherThanThrowing() {
        let reader = CursorLocalSessionReader(
            databasePath: "/nonexistent/path/state.vscdb"
        )
        XCTAssertFalse(reader.isAvailable)
        XCTAssertTrue(reader.readComposers().isEmpty)
    }

    /// A file that is not a SQLite database must degrade to empty, not crash.
    func testUnreadableStoreReadsAsEmpty() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("not-a-database-\(UUID().uuidString).vscdb")
        try Data("definitely not sqlite".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = CursorLocalSessionReader(databasePath: url.path)
        XCTAssertTrue(reader.isAvailable)
        XCTAssertTrue(reader.readComposers().isEmpty)
    }

    func testReadsComposersFromTheLiveStore() throws {
        let reader = try liveReader()
        let rows = reader.readComposers()
        try XCTSkipIf(rows.isEmpty, "Cursor is installed but has no composers yet")

        for (header, metadata) in rows {
            XCTAssertFalse(header.composerId.isEmpty)
            XCTAssertEqual(header.composerId, metadata.composerId)
            XCTAssertGreaterThanOrEqual(metadata.generatingBubbleCount, 0)
        }
    }

    func testLiveStoreRespectsTheReadLimit() throws {
        let reader = try liveReader()
        XCTAssertLessThanOrEqual(reader.readComposers(limit: 3).count, 3)
    }

    /// The end-to-end privacy assertion: whatever is in the real store, nothing
    /// that reaches an `AgentSession` may contain conversation content.
    func testLiveSessionsCarryNoFreeTextFields() throws {
        let reader = try liveReader()
        let rows = reader.readComposers()
        try XCTSkipIf(rows.isEmpty, "Cursor is installed but has no composers yet")

        let now = Date()
        for (header, metadata) in rows {
            guard let session = CursorSessionMapper.session(
                metadata: metadata,
                header: header,
                observedAt: now
            ) else { continue }

            XCTAssertNil(session.currentActivity)
            XCTAssertNil(session.projectName)
            XCTAssertNil(session.workingDirectory)
            // The only free-form string on the row is the generated label.
            XCTAssertTrue(
                session.displayName.hasPrefix("Cursor Agent ")
                    || session.displayName.hasPrefix("Cursor Chat "),
                "unexpected display name: \(session.displayName)"
            )
            if let model = session.model {
                XCTAssertEqual(model.provenance, .localSessionMetadata)
                XCTAssertFalse(model.identifier.contains(" "))
            }
        }
    }
}
