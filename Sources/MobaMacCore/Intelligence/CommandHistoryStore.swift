import Foundation
import SQLite3

public struct CommandHistoryEntry: Equatable, Hashable, Sendable, Identifiable {
    public var id: String { "\(hostKey)::\(command)" }
    public let hostKey: String
    public let command: String
    public let frequency: Int
    public let lastUsedAt: TimeInterval

    public init(hostKey: String, command: String, frequency: Int, lastUsedAt: TimeInterval) {
        self.hostKey = hostKey
        self.command = command
        self.frequency = frequency
        self.lastUsedAt = lastUsedAt
    }
}

/// Zero-dependency local SQLite3 store for per-host and global command history prediction.
public final class CommandHistoryStore: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?
    public let databaseURL: URL

    public init(databaseURL: URL? = nil) {
        let resolvedURL: URL
        if let databaseURL {
            resolvedURL = databaseURL
        } else {
            let paths = AppPaths()
            try? paths.ensureDirectoriesExist()
            resolvedURL = paths.baseDirectory.appendingPathComponent("history.sqlite")
        }
        self.databaseURL = resolvedURL
        openDatabase()
    }

    deinit {
        lock.withLock {
            if let db {
                sqlite3_close(db)
                self.db = nil
            }
        }
    }

    private func openDatabase() {
        let dir = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var handle: OpaquePointer?
        guard sqlite3_open_v2(
            databaseURL.path,
            &handle,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        ) == SQLITE_OK, let handle else {
            return
        }
        self.db = handle

        let createSQL = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE IF NOT EXISTS command_history (
            host_key TEXT NOT NULL,
            command TEXT NOT NULL,
            frequency INTEGER NOT NULL DEFAULT 1,
            last_used_at REAL NOT NULL,
            PRIMARY KEY (host_key, command)
        );
        CREATE INDEX IF NOT EXISTS idx_history_cmd ON command_history(command);
        CREATE INDEX IF NOT EXISTS idx_history_host_used ON command_history(host_key, last_used_at DESC);
        """
        sqlite3_exec(handle, createSQL, nil, nil, nil)
    }

    public func record(command rawCommand: String, hostKey: String) {
        let trimmed = rawCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 1024 else { return }
        // Do not persist lines that look like inline passwords or secrets
        let lower = trimmed.lowercased()
        if lower.contains("password=") || lower.contains("passwd=") || lower.contains("token=") || lower.contains("secret=") {
            return
        }

        let now = Date().timeIntervalSince1970
        lock.withLock {
            guard let db else { return }
            let sql = """
            INSERT INTO command_history (host_key, command, frequency, last_used_at)
            VALUES (?1, ?2, 1, ?3)
            ON CONFLICT(host_key, command) DO UPDATE SET
                frequency = frequency + 1,
                last_used_at = excluded.last_used_at;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
            defer { sqlite3_finalize(stmt) }

            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, hostKey, -1, transient)
            sqlite3_bind_text(stmt, 2, trimmed, -1, transient)
            sqlite3_bind_double(stmt, 3, now)
            sqlite3_step(stmt)
        }
    }

    /// Returns the best matching suffix (ghost text) for `prefix`, prioritizing current host first.
    public func predictGhostSuffix(prefix: String, hostKey: String) -> String? {
        guard prefix.count >= 2 else { return nil }
        let matches = searchPrefix(prefix: prefix, hostKey: hostKey, limit: 1)
        guard let best = matches.first, best.command.count > prefix.count, best.command.hasPrefix(prefix) else {
            return nil
        }
        return String(best.command.dropFirst(prefix.count))
    }

    /// Searches commands starting with `prefix`, ranking current-host matches above global fallback.
    public func searchPrefix(prefix: String, hostKey: String, limit: Int = 8) -> [CommandHistoryEntry] {
        guard !prefix.isEmpty else { return [] }
        let escaped = prefix
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_") + "%"

        return lock.withLock {
            guard let db else { return [] }
            let sql = """
            SELECT host_key, command, SUM(frequency) as total_freq, MAX(last_used_at) as latest,
                   MAX(CASE WHEN host_key = ?1 THEN 1 ELSE 0 END) as same_host
            FROM command_history
            WHERE command LIKE ?2 ESCAPE '\\'
            GROUP BY command
            ORDER BY same_host DESC, total_freq DESC, latest DESC
            LIMIT ?3;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }

            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(stmt, 1, hostKey, -1, transient)
            sqlite3_bind_text(stmt, 2, escaped, -1, transient)
            sqlite3_bind_int(stmt, 3, Int32(limit))

            var results: [CommandHistoryEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let hk = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let cmd = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let freq = Int(sqlite3_column_int(stmt, 2))
                let used = sqlite3_column_double(stmt, 3)
                results.append(CommandHistoryEntry(hostKey: hk, command: cmd, frequency: freq, lastUsedAt: used))
            }
            return results
        }
    }

    public func recentCommands(hostKey: String, limit: Int = 20) -> [CommandHistoryEntry] {
        search("", hostKey: hostKey, limit: limit)
    }

    public func search(_ query: String, hostKey: String?, limit: Int = 80) -> [CommandHistoryEntry] {
        lock.withLock {
            guard let db else { return [] }
            let sql = """
            SELECT host_key, command, frequency, last_used_at
            FROM command_history
            WHERE (?1 IS NULL OR host_key = ?1) AND instr(lower(command), lower(?3)) > 0
            ORDER BY last_used_at DESC
            LIMIT ?2;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
            defer { sqlite3_finalize(stmt) }

            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            if let hostKey { sqlite3_bind_text(stmt, 1, hostKey, -1, transient) }
            else { sqlite3_bind_null(stmt, 1) }
            sqlite3_bind_int(stmt, 2, Int32(clamping: max(1, limit)))
            sqlite3_bind_text(stmt, 3, query, -1, transient)

            var results: [CommandHistoryEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let hk = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let cmd = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let freq = Int(sqlite3_column_int(stmt, 2))
                let used = sqlite3_column_double(stmt, 3)
                results.append(CommandHistoryEntry(hostKey: hk, command: cmd, frequency: freq, lastUsedAt: used))
            }
            return results
        }
    }
}
