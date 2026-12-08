import Foundation

public struct CodexUnreadState: Equatable, Sendable {
    public static let empty = CodexUnreadState(threadIDsByHost: [:])

    public let threadIDsByHost: [String: Set<String>]

    public init(threadIDsByHost: [String: Set<String>]) {
        self.threadIDsByHost = threadIDsByHost
    }

    public func threadIDs(hostID: String = "local") -> Set<String> {
        threadIDsByHost[hostID] ?? []
    }

    public func allThreadIDs() -> Set<String> {
        threadIDsByHost.values.reduce(into: Set<String>()) { result, threadIDs in
            result.formUnion(threadIDs)
        }
    }

    public func isUnread(threadID: String, hostID: String = "local") -> Bool {
        if threadIDsByHost[hostID]?.contains(threadID) == true {
            return true
        }

        return threadIDsByHost.values.contains { $0.contains(threadID) }
    }
}

public final class CodexUnreadStateReader {
    struct DesktopState {
        let unread: CodexUnreadState
        let usesExactUnreadIDs: Bool
        let projectsByThreadID: [String: CodexProject]
    }

    private struct FileVersion: Equatable {
        let modifiedAt: Date
        let size: UInt64
        let fileNumber: UInt64
    }

    private let codexHome: URL
    private let fileManager: FileManager
    private let sqlite: CodexDesktopSQLiteReader
    private var desktopCache: (version: FileVersion?, settings: [String: String]?, state: DesktopState)?
    private var titleCache: (FileVersion, [String: String])?

    public init(codexHome: URL, fileManager: FileManager = .default) {
        self.codexHome = codexHome
        self.fileManager = fileManager
        self.sqlite = CodexDesktopSQLiteReader(codexHome: codexHome)
    }

    public func load() -> CodexUnreadState {
        desktopState().unread
    }

    func desktopState() -> DesktopState {
        let stateFile = codexHome.appendingPathComponent(".codex-global-state.json")
        let version = version(of: stateFile)
        let settings = sqlite.settings() ?? desktopCache?.settings
        if let cache = desktopCache, cache.version == version, cache.settings == settings {
            return cache.state
        }

        var root: [String: Any] = [:]
        if version != nil, let data = try? Data(contentsOf: stateFile) {
            root = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        }

        func setting(_ key: String) -> Any? {
            guard let raw = settings?[key] else { return root[key] }
            return try? JSONSerialization.jsonObject(with: Data(raw.utf8))
        }

        let persistedState = root["electron-persisted-atom-state"] as? [String: Any]
        let unreadByHost = persistedState?["unread-thread-ids-by-host-v1"] as? [String: Any] ?? [:]
        var threadIDsByHost: [String: Set<String>] = [:]
        for (hostID, value) in unreadByHost {
            guard let threadIDs = value as? [String] else { continue }
            threadIDsByHost[hostID] = Set(threadIDs.filter { !$0.isEmpty })
        }
        let key = "electron-thread-read-state-v1"
        let readState = (settings == nil ? root[key] : settings?[key].flatMap {
            try? JSONSerialization.jsonObject(with: Data($0.utf8))
        }) as? [String: Any]
        let usesExactUnreadIDs = settings != nil || readState != nil
        if usesExactUnreadIDs {
            threadIDsByHost.removeAll()
            // Desktop keeps a separate list for each sign-in identity.
            if let identities = readState?["unreadByIdentity"] as? [String: [String: [String]]],
               identities.count == 1, let hosts = identities.values.first {
                for (host, ids) in hosts {
                    let hostID = host.hasPrefix("local:") ? "local" : host
                    threadIDsByHost[hostID, default: []].formUnion(ids.filter { !$0.isEmpty })
                }
            }
        }

        let projects = setting("local-projects") as? [String: [String: Any]] ?? [:]
        let assignments = setting("thread-project-assignments") as? [String: [String: Any]] ?? [:]
        var projectsByThreadID: [String: CodexProject] = [:]
        for (threadID, assignment) in assignments {
            guard assignment["projectKind"] as? String == "local",
                  let id = assignment["projectId"] as? String,
                  let name = (projects[id]?["name"] as? String)?.nilIfEmpty else { continue }
            projectsByThreadID[threadID] = CodexProject(id: id, name: name)
        }

        let state = DesktopState(
            unread: CodexUnreadState(threadIDsByHost: threadIDsByHost),
            usesExactUnreadIDs: usesExactUnreadIDs,
            projectsByThreadID: projectsByThreadID
        )
        desktopCache = (version, settings, state)
        return state
    }

    func chatTitles() -> [String: String] {
        let index = codexHome.appendingPathComponent("session_index.jsonl")
        guard let version = version(of: index) else {
            titleCache = nil
            return [:]
        }
        if let (cachedVersion, titles) = titleCache, cachedVersion == version {
            return titles
        }
        guard let data = try? Data(contentsOf: index) else { return [:] }

        var titles: [String: String] = [:]
        for line in data.split(separator: 0x0A) {
            guard let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  let id = entry["id"] as? String,
                  let title = entry["thread_name"] as? String else { continue }
            titles[id] = title.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        }
        titleCache = (version, titles)
        return titles
    }

    private func version(of url: URL) -> FileVersion? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let modifiedAt = attributes[.modificationDate] as? Date,
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value else { return nil }
        return FileVersion(modifiedAt: modifiedAt, size: size, fileNumber: fileNumber)
    }
}
