import Foundation
import SQLite3

struct CodexReadReceipts {
    var readThreadIDs: Set<String> = []
    var unreadSessions: [String: CodexSession] = [:]
}

struct CodexReadReceiptReader {
    let codexHome: URL

    func load(projects: [String: CodexProject]) -> CodexReadReceipts {
        let url = codexHome.appendingPathComponent("state_5.sqlite")
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            return CodexReadReceipts()
        }

        let sql = """
            SELECT r.thread_id, r.first_unread_turn IS NOT NULL AND t.archived = 0,
                   t.name, t.originator, t.cwd, t.rollout_path, t.recency_at_ms,
                   p.id, p.name
            FROM thread_read_receipts AS r
            LEFT JOIN threads AS t ON t.id = r.thread_id
            LEFT JOIN projects AS p ON p.id = t.project_id
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            return CodexReadReceipts()
        }
        defer { sqlite3_finalize(statement) }

        var result = CodexReadReceipts()
        var code = sqlite3_step(statement)
        while code == SQLITE_ROW {
            if let id = string(statement, 0) {
                if sqlite3_column_int(statement, 1) != 0 {
                    let cwd = string(statement, 4) ?? ""
                    let name = string(statement, 2)
                    let updatedAt = sqlite3_column_int64(statement, 6)
                    var project = projects[id]
                    if project == nil, let projectID = string(statement, 7), let projectName = string(statement, 8) {
                        project = CodexProject(id: projectID, name: projectName)
                    }
                    result.unreadSessions[id] = CodexSession(
                        id: id,
                        title: cwd.isEmpty ? "Codex" : URL(fileURLWithPath: cwd).lastPathComponent,
                        rolloutPath: string(statement, 5) ?? id,
                        cwd: cwd,
                        client: CodexSessionClient.classify(originator: string(statement, 3)),
                        updatedAt: updatedAt > 0 ? Date(timeIntervalSince1970: Double(updatedAt) / 1_000) : nil,
                        activeStartedAt: nil,
                        lastEventAt: nil,
                        statusLabel: nil,
                        isUnread: true,
                        chatTitle: name,
                        project: project
                    )
                } else {
                    result.readThreadIDs.insert(id)
                }
            }
            code = sqlite3_step(statement)
        }
        return code == SQLITE_DONE ? result : CodexReadReceipts()
    }

    private func string(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let start = sqlite3_column_text(statement, index) else { return nil }
        let bytes = UnsafeBufferPointer(start: start, count: Int(sqlite3_column_bytes(statement, index)))
        return String(bytes: bytes, encoding: .utf8)?.nilIfEmpty
    }
}
