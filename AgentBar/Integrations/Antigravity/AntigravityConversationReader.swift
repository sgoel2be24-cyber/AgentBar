import Foundation
import SQLite3

/// Content-blind view of one Antigravity conversation.
struct AntigravityConversation: Hashable, Sendable {
    /// The conversation UUID, taken from the database filename.
    let id: String
    /// Number of trajectory steps recorded so far. Growth between polls is what
    /// identifies a conversation that is currently working.
    let stepCount: Int
    /// Status of the newest step. Antigravity writes `3` for a finished step
    /// (observed across a completed run on 2026-08-14); other values are
    /// recorded but deliberately not interpreted, because no live run has been
    /// sampled to establish what they mean.
    let latestStatus: Int?
    /// Last write to the conversation database.
    let updatedAt: Date?
}

/// Reads Antigravity's local conversation databases.
///
/// # Privacy boundary
///
/// Antigravity stores each conversation as SQLite at
/// `~/.gemini/antigravity/conversations/<uuid>.db`. Its `steps` table keeps the
/// conversation itself in blob columns — `step_payload`, `metadata`,
/// `render_info`, `task_details`, `error_details`, `permissions` — and a full
/// transcript is written alongside it under
/// `~/.gemini/antigravity/brain/<uuid>/.system_generated/logs/`.
///
/// **None of that is ever opened.** This reader touches only `idx`, `status`,
/// and row counts; the blob columns are never named in a query and the `brain`
/// directory is never read. ``allowedColumns`` exists so a test can assert the
/// query surface has not grown to include a content column.
struct AntigravityConversationReader: Sendable {
    let conversationsDirectory: URL

    /// The only columns this reader will ever select.
    static let allowedColumns: Set<String> = ["idx", "status"]

    /// Columns that hold conversation content and must never be selected.
    static let forbiddenColumns: Set<String> = [
        "step_payload",
        "metadata",
        "render_info",
        "task_details",
        "error_details",
        "permissions",
        "data"
    ]

    static let defaultConversationsDirectory: URL = {
        FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/antigravity/conversations")
    }()

    /// A long-lived install accumulates conversations; only the most recently
    /// written ones can plausibly be active.
    static let maximumConversations = 40

    init(
        conversationsDirectory: URL = AntigravityConversationReader.defaultConversationsDirectory
    ) {
        self.conversationsDirectory = conversationsDirectory
    }

    var isAvailable: Bool {
        FileManager.default.fileExists(atPath: conversationsDirectory.path)
    }

    /// Conversation databases, newest first.
    ///
    /// Returns empty rather than throwing when Antigravity is absent or its
    /// schema has moved: Google owns this format, and drift must degrade to
    /// "no Antigravity sessions" rather than to a broken popover.
    func read(limit: Int = AntigravityConversationReader.maximumConversations) -> [AntigravityConversation] {
        guard isAvailable,
              let entries = try? FileManager.default.contentsOfDirectory(
                at: conversationsDirectory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
              ) else {
            return []
        }

        let databases = entries
            .filter { $0.pathExtension == "db" }
            .compactMap { url -> (URL, Date)? in
                let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
                    .contentModificationDate
                return (url, modified ?? .distantPast)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(limit)

        return databases.compactMap { url, modified in
            conversation(at: url, updatedAt: modified)
        }
    }

    private func conversation(at url: URL, updatedAt: Date) -> AntigravityConversation? {
        var db: OpaquePointer?
        // Read-only with the WAL consulted, so a conversation Antigravity is
        // actively writing is observed without taking a lock on it.
        let uri = "file:\(url.path)?mode=ro"
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else {
            sqlite3_close(db)
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 200)

        // Only `idx` and `status` are named; every content column is left alone.
        let sql = "SELECT count(*), (SELECT status FROM steps ORDER BY idx DESC LIMIT 1) FROM steps"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let count = Int(sqlite3_column_int(stmt, 0))
        let status: Int? = sqlite3_column_type(stmt, 1) == SQLITE_NULL
            ? nil
            : Int(sqlite3_column_int(stmt, 1))

        return AntigravityConversation(
            id: url.deletingPathExtension().lastPathComponent,
            stepCount: count,
            latestStatus: status,
            updatedAt: updatedAt
        )
    }
}
