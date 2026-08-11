import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum CursorObserverSettings {
    /// Reading Cursor's editor store is opt-out rather than opt-in: it touches
    /// the same file the usage provider already reads, needs no new system
    /// permission, and carries no conversation content.
    static let enabledKey = "cursorLocalSessionObserverEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }
}

/// Reads Cursor's local editor store for session metadata only.
///
/// The store is the same `state.vscdb` the usage provider already reads the
/// session token from, so this adds no new file access. It is opened
/// **read-only** and never written to; Cursor keeps it in WAL mode while the
/// editor is running, so the connection also opens the sidecar journals for
/// reading and takes no locks that could block the editor.
///
/// Everything that leaves this type has passed through ``CursorComposerMetadata``,
/// whose decoder discards every field that is not on the allowlist — so
/// conversation content never reaches the caller.
struct CursorLocalSessionReader: Sendable {
    let databasePath: String

    /// Rows are ordered by recency and capped, so a long-lived install does not
    /// hand the mapper thousands of composers.
    static let maximumComposers = 60

    static let defaultDatabasePath: String = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/Cursor/User/globalStorage/state.vscdb"
    }()

    init(databasePath: String = CursorLocalSessionReader.defaultDatabasePath) {
        self.databasePath = databasePath
    }

    var isAvailable: Bool {
        FileManager.default.fileExists(atPath: databasePath)
    }

    /// Reads recent composers, newest first.
    ///
    /// Returns an empty array rather than throwing when the store is missing,
    /// locked, or shaped differently than expected: Cursor owns this schema and
    /// may change it, and a schema drift must degrade to "no Cursor sessions"
    /// rather than to a broken popover.
    func readComposers(limit: Int = CursorLocalSessionReader.maximumComposers) -> [(CursorComposerHeader, CursorComposerMetadata)] {
        guard isAvailable else { return [] }
        var db: OpaquePointer?
        // `file:` + `mode=ro` rather than SQLITE_OPEN_READONLY alone so the WAL
        // sidecar is consulted and we observe the editor's committed state.
        let uri = "file:\(databasePath)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return []
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        let headers = readHeaders(db: db, limit: limit)
        guard !headers.isEmpty else { return [] }

        var results: [(CursorComposerHeader, CursorComposerMetadata)] = []
        results.reserveCapacity(headers.count)
        for header in headers {
            guard let metadata = readMetadata(db: db, composerId: header.composerId) else {
                continue
            }
            results.append((header, metadata))
        }
        return results
    }

    // MARK: - composerHeaders

    private func readHeaders(db: OpaquePointer?, limit: Int) -> [CursorComposerHeader] {
        let sql = """
        SELECT composerId, workspaceId, createdAt, lastUpdatedAt, isArchived, isSubagent, value
        FROM composerHeaders
        ORDER BY recency DESC
        LIMIT ?
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))

        var headers: [CursorComposerHeader] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idText = sqlite3_column_text(stmt, 0) else { continue }
            let composerId = String(cString: idText)
            let workspaceId = sqlite3_column_text(stmt, 1).map { String(cString: $0) }
            let createdAt = Self.date(fromMilliseconds: sqlite3_column_int64(stmt, 2))
            let updatedAt = Self.date(fromMilliseconds: sqlite3_column_int64(stmt, 3))
            let isArchived = sqlite3_column_int(stmt, 4) != 0
            let isSubagent = sqlite3_column_int(stmt, 5) != 0
            let flags = sqlite3_column_text(stmt, 6)
                .map { String(cString: $0) }
                .flatMap { Self.decodeHeaderFlags($0) }

            headers.append(
                CursorComposerHeader(
                    composerId: composerId,
                    workspaceId: workspaceId,
                    createdAt: createdAt,
                    lastUpdatedAt: updatedAt,
                    isArchived: isArchived,
                    isSubagent: isSubagent,
                    hasBlockingPendingActions: flags?.hasBlockingPendingActions ?? false,
                    hasUnreadMessages: flags?.hasUnreadMessages ?? false,
                    isDraft: flags?.isDraft ?? false
                )
            )
        }
        return headers
    }

    /// The header `value` column is a JSON blob. Only three booleans are read
    /// from it, through a narrow decodable type for the same reason the
    /// composer metadata uses one.
    struct HeaderFlags: Decodable, Sendable {
        let hasBlockingPendingActions: Bool?
        let hasUnreadMessages: Bool?
        let isDraft: Bool?
    }

    static func decodeHeaderFlags(_ json: String) -> HeaderFlags? {
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(HeaderFlags.self, from: data)
    }

    /// Number of conversation rows Cursor has written per composer.
    ///
    /// This is the only usable liveness signal Cursor exposes on disk. The
    /// `generatingBubbleIds` field inside `composerData` stays **empty even
    /// while an agent is actively streaming** — verified against a live run on
    /// 2026-08-11 — because Cursor keeps it in memory. What does move is the
    /// `bubbleId:<composerId>:<bubbleId>` rows, which grew by roughly five
    /// every four seconds throughout that run.
    ///
    /// Only keys are counted; no bubble value is ever read, so no conversation
    /// content crosses this boundary.
    func readBubbleCounts() -> [String: Int] {
        guard isAvailable else { return [:] }
        var db: OpaquePointer?
        let uri = "file:\(databasePath)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return [:]
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)
        return readBubbleCounts(db: db)
    }

    /// `bubbleId:` is nine characters, so the composer UUID starts at 10 and
    /// runs 36 characters.
    private func readBubbleCounts(db: OpaquePointer?) -> [String: Int] {
        let sql = """
        SELECT substr(key, 10, 36) AS composer, count(*)
        FROM cursorDiskKV
        WHERE key LIKE 'bubbleId:%'
        GROUP BY composer
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(stmt) }

        var counts: [String: Int] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let idText = sqlite3_column_text(stmt, 0) else { continue }
            counts[String(cString: idText)] = Int(sqlite3_column_int(stmt, 1))
        }
        return counts
    }

    // MARK: - composerData

    private func readMetadata(db: OpaquePointer?, composerId: String) -> CursorComposerMetadata? {
        let sql = "SELECT value FROM cursorDiskKV WHERE key = ?"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }

        let key = "composerData:\(composerId)"
        sqlite3_bind_text(stmt, 1, key, -1, sqliteTransient)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let text = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        let json = String(cString: text)
        guard let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CursorComposerMetadata.self, from: data)
    }

    // MARK: - Helpers

    /// Cursor stores epoch milliseconds. `0` means "not set" rather than 1970.
    static func date(fromMilliseconds milliseconds: Int64) -> Date? {
        guard milliseconds > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }
}
