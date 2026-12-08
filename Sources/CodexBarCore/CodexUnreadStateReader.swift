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
        let projectsByThreadID: [String: CodexProject]

        static let empty = DesktopState(unread: .empty, projectsByThreadID: [:])
    }

    private struct FileVersion: Equatable {
        let modifiedAt: Date
        let size: UInt64
        let fileNumber: UInt64
    }

    private let codexHome: URL
    private let fileManager: FileManager
    private var desktopCache: (FileVersion, DesktopState)?
    private var titleCache: (FileVersion, [String: String])?

    public init(codexHome: URL, fileManager: FileManager = .default) {
        self.codexHome = codexHome
        self.fileManager = fileManager
    }

    public func load() -> CodexUnreadState {
        desktopState().unread
    }

    func desktopState() -> DesktopState {
        let stateFile = codexHome.appendingPathComponent(".codex-global-state.json")
        guard let version = version(of: stateFile) else {
            desktopCache = nil
            return .empty
        }
        if let (cachedVersion, state) = desktopCache, cachedVersion == version {
            return state
        }
        guard let data = try? Data(contentsOf: stateFile),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .empty
        }

        let persistedState = root["electron-persisted-atom-state"] as? [String: Any]
        let unreadByHost = persistedState?["unread-thread-ids-by-host-v1"] as? [String: Any] ?? [:]
        var threadIDsByHost: [String: Set<String>] = [:]
        for (hostID, value) in unreadByHost {
            guard let threadIDs = value as? [String] else { continue }
            threadIDsByHost[hostID] = Set(threadIDs.filter { !$0.isEmpty })
        }
        let readState = root["electron-thread-read-state-v1"] as? [String: Any]
        if let unreadByIdentity = readState?["unreadByIdentity"] as? [String: [String: [String]]] {
            threadIDsByHost.removeAll()
            for hosts in unreadByIdentity.values {
                for (host, ids) in hosts {
                    let hostID = host.hasPrefix("local:") ? "local" : host
                    threadIDsByHost[hostID, default: []].formUnion(ids.filter { !$0.isEmpty })
                }
            }
        }

        let projects = root["local-projects"] as? [String: [String: Any]] ?? [:]
        let assignments = root["thread-project-assignments"] as? [String: [String: Any]] ?? [:]
        var projectsByThreadID: [String: CodexProject] = [:]
        for (threadID, assignment) in assignments {
            guard assignment["projectKind"] as? String == "local",
                  let id = assignment["projectId"] as? String,
                  let name = (projects[id]?["name"] as? String)?.nilIfEmpty else { continue }
            projectsByThreadID[threadID] = CodexProject(id: id, name: name)
        }

        let state = DesktopState(
            unread: CodexUnreadState(threadIDsByHost: threadIDsByHost),
            projectsByThreadID: projectsByThreadID
        )
        desktopCache = (version, state)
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
