import Foundation
import SQLite3

struct CodexIndexedUnreadChats {
    var hiddenIDs: Set<String> = []
    var sessions: [String: CodexSession] = [:]
}

struct CodexDesktopSQLiteReader {
    let codexHome: URL

    func settings() -> [String: String]? {
        let query = """
            SELECT key, value FROM settings
            WHERE scope = 'global'
              AND key IN ('electron-thread-read-state-v1', 'local-projects', 'thread-project-assignments')
            """
        var settings: [String: String] = [:]
        let valid = read(".codex-global-state.sqlite", query: query) { row in
            if let key = string(row, 0) {
                settings[key] = string(row, 1)
            }
        }
        return valid ? settings : nil
    }

    func unreadChats(ids: Set<String>, projects: [String: CodexProject]) -> CodexIndexedUnreadChats {
        var result = CodexIndexedUnreadChats()
        guard !ids.isEmpty,
              let encoded = try? JSONEncoder().encode(Array(ids)),
              let parameter = String(data: encoded, encoding: .utf8) else { return result }

        let query = """
            SELECT t.id, t.archived = 0 AND t.attached_thread_parent_id IS NULL
                         AND COALESCE(t.thread_source, 'user') <> 'subagent'
                         AND COALESCE(t.source, '') NOT LIKE '{"subagent":%',
                   t.name, t.originator, t.cwd, t.rollout_path, t.recency_at_ms, p.id, p.name
            FROM json_each(?1) AS unread
            JOIN threads AS t ON t.id = unread.value
            LEFT JOIN projects AS p ON p.id = t.project_id
            """
        let valid = read("state_5.sqlite", query: query, parameter: parameter) { row in
            guard let id = string(row, 0) else { return }
            guard sqlite3_column_int(row, 1) != 0 else {
                result.hiddenIDs.insert(id)
                return
            }

            let cwd = string(row, 4) ?? ""
            let updatedAt = sqlite3_column_int64(row, 6)
            var project = projects[id]
            if project == nil, let projectID = string(row, 7), let name = string(row, 8) {
                project = CodexProject(id: projectID, name: name)
            }
            result.sessions[id] = CodexSession(
                id: id,
                title: cwd.isEmpty ? "Codex" : URL(fileURLWithPath: cwd).lastPathComponent,
                rolloutPath: string(row, 5) ?? id,
                cwd: cwd,
                client: CodexSessionClient.classify(originator: string(row, 3)),
                updatedAt: updatedAt > 0 ? Date(timeIntervalSince1970: Double(updatedAt) / 1_000) : nil,
                activeStartedAt: nil,
                lastEventAt: nil,
                statusLabel: nil,
                isUnread: true,
                chatTitle: string(row, 2),
                project: project
            )
        }
        return valid ? result : CodexIndexedUnreadChats()
    }

    private func read(
        _ file: String, query: String, parameter: String? = nil, row: (OpaquePointer) -> Void
    ) -> Bool {
        let url = codexHome.appendingPathComponent(file)
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }

        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &prepared, nil) == SQLITE_OK,
              let statement = prepared else { return false }
        defer { sqlite3_finalize(statement) }
        if let parameter {
            let copyBinding = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, parameter, -1, copyBinding) == SQLITE_OK else { return false }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return true
            default: return false
            }
        }
    }

    private func string(_ row: OpaquePointer, _ index: Int32) -> String? {
        guard let start = sqlite3_column_text(row, index) else { return nil }
        let bytes = UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(row, index)))
        return String(bytes: bytes, encoding: .utf8)?.nilIfEmpty
    }
}
