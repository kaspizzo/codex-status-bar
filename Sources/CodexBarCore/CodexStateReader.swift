import Foundation

public final class CodexStateReader {
    private typealias SessionFileRecord = (url: URL, modifiedAt: Date)

    private struct CachedRollout {
        let fileNumber: UInt64
        let volumeNumber: UInt64
        let modifiedAt: Date
        let size: UInt64
        let completeState: RolloutParser.State
        let completeOffset: UInt64
        let boundary: Data
        let parsed: ParsedRollout
    }

    private struct ActiveRollout {
        let activeAgent: ActiveAgent
        let session: CodexSession
        let lastSeenAt: Date
    }

    private struct SnapshotCandidate {
        let parsed: ParsedRollout
        let activeAgent: ActiveAgent?
        let session: CodexSession

        var sortDate: Date {
            session.lastEventAt ?? session.updatedAt ?? .distantPast
        }
    }

    private struct SessionSelection {
        let scannedAt: Date
        let threadLimit: Int
        let unreadThreadIDs: Set<String>
        let files: [URL: Date]
    }

    private struct RecentChatSelection {
        let scannedAt: Date
        let excludedIDs: Set<String>
        let sessions: [CodexSession]
    }

    private static let recentChatLimit = 6
    private static let recentScanInterval: TimeInterval = 5

    private let codexHome: URL
    private let parser: RolloutParser
    private let fileManager: FileManager
    private let desktopReader: CodexUnreadStateReader
    private let sqlite: CodexDesktopSQLiteReader
    private let sessionDiscoveryInterval: TimeInterval
    private var cache: [String: CachedRollout] = [:]
    private var activeRollouts: [String: ActiveRollout] = [:]
    private var sessionSelection: SessionSelection?
    private var recentChatSelection: RecentChatSelection?

    public var staleAfter: TimeInterval = 6 * 60 * 60
    public var missingActiveSessionGrace: TimeInterval = 5
    public var threadLimit: Int = 20

    public init(
        codexHome: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        parser: RolloutParser = RolloutParser(),
        fileManager: FileManager = .default,
        sessionDiscoveryInterval: TimeInterval = 0
    ) {
        let resolvedHome = codexHome ?? Self.resolveCodexHome(environment: environment, fileManager: fileManager)
        self.codexHome = resolvedHome
        self.parser = parser
        self.fileManager = fileManager
        self.desktopReader = CodexUnreadStateReader(codexHome: resolvedHome, fileManager: fileManager)
        self.sqlite = CodexDesktopSQLiteReader(codexHome: resolvedHome)
        self.sessionDiscoveryInterval = sessionDiscoveryInterval
    }

    public static func resolveCodexHome(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> URL {
        let defaultHome = fileManager.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        guard let value = environment["CODEX_HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty
        else {
            return defaultHome
        }

        let expandedPath = NSString(string: value).expandingTildeInPath
        return URL(fileURLWithPath: expandedPath).standardizedFileURL
    }

    public func loadSnapshot(now: Date = Date(), includeRecent: Bool = false) -> CodexSnapshot {
        let desktop = desktopReader.desktopState()
        let savedIDs = desktop.unread.allThreadIDs()
        let indexedUnread = sqlite.unreadChats(ids: savedIDs, projects: desktop.projectsByThreadID)
        let unreadIDs = savedIDs.subtracting(indexedUnread.hiddenIDs)
        return buildSnapshot(
            from: threadRecords(unreadThreadIDs: unreadIDs, now: now),
            projects: desktop.projectsByThreadID,
            chatTitles: desktopReader.chatTitles(),
            unreadIDs: unreadIDs,
            usesExactUnreadIDs: desktop.usesExactUnreadIDs,
            indexedUnread: indexedUnread.sessions,
            includeRecent: includeRecent,
            now: now,
            lastError: nil
        )
    }

    private func buildSnapshot(
        from records: [ThreadRecord],
        projects: [String: CodexProject],
        chatTitles: [String: String],
        unreadIDs: Set<String>,
        usesExactUnreadIDs: Bool,
        indexedUnread: [String: CodexSession],
        includeRecent: Bool,
        now: Date,
        lastError: String?
    ) -> CodexSnapshot {
        var candidates: [SnapshotCandidate] = []
        var latestUsage: UsageSnapshot?
        var observedPaths: Set<String> = []

        for record in records {
            guard let parsed = parseCached(path: record.rolloutPath) else { continue }
            observedPaths.insert(record.rolloutPath)
            let thread = threadRecord(for: record, parsed: parsed)

            let activeAgent = parsed.activeAgent(thread: thread, now: now, staleAfter: staleAfter)

            let indexedSession = indexedUnread[thread.id]
            let isSubagent = parsed.metadata?.threadSource == "subagent" || parsed.metadata?.source == "subagent"
            let unread = !isSubagent && (unreadIDs.contains(thread.id)
                || !usesExactUnreadIDs && !parsed.relatedSessionIDs.isDisjoint(with: unreadIDs))
            let session = CodexSession(
                id: thread.id,
                title: thread.title,
                rolloutPath: thread.rolloutPath,
                cwd: thread.cwd,
                client: parsed.metadata?.client,
                updatedAt: thread.updatedAt,
                activeStartedAt: activeAgent?.startedAt,
                lastEventAt: parsed.latestEventAt,
                statusLabel: activeAgent?.label,
                isUnread: unread,
                chatTitle: indexedSession?.chatTitle ?? chatTitles[thread.id] ?? chatTitles[record.id],
                project: projects[thread.id] ?? projects[record.id] ?? indexedSession?.project,
                isSubagent: isSubagent,
                didCompleteLastTask: parsed.didCompleteLastTask,
                lastCompletedAt: parsed.lastSuccessfulCompletionAt
            )
            candidates.append(SnapshotCandidate(parsed: parsed, activeAgent: activeAgent, session: session))

            if let usage = parsed.usage,
               latestUsage.map({ usage.capturedAt > $0.capturedAt }) ?? true {
                latestUsage = usage
            }
        }

        let visibleCandidates = usesExactUnreadIDs ? deduplicateCandidates(candidates) : collapseImportedAliases(candidates)
        let visiblePaths = Set(visibleCandidates.map(\.session.rolloutPath))
        for path in observedPaths where !visiblePaths.contains(path) {
            activeRollouts[path] = nil
        }

        var activeAgents = visibleCandidates.compactMap(\.activeAgent)
        var sessions = visibleCandidates.map(\.session)

        for candidate in visibleCandidates {
            if let activeAgent = candidate.activeAgent {
                activeRollouts[candidate.session.rolloutPath] = ActiveRollout(
                    activeAgent: activeAgent,
                    session: candidate.session,
                    lastSeenAt: now
                )
            } else {
                activeRollouts[candidate.session.rolloutPath] = nil
            }
        }

        for (path, activeRollout) in activeRollouts where !observedPaths.contains(path) {
            guard now.timeIntervalSince(activeRollout.lastSeenAt) <= missingActiveSessionGrace else {
                activeRollouts[path] = nil
                continue
            }

            activeAgents.append(activeRollout.activeAgent)
            sessions.append(activeRollout.session)
        }

        let representedIDs = candidates.reduce(into: Set(sessions.map(\.id))) { ids, candidate in
            ids.insert(candidate.session.id)
            if !usesExactUnreadIDs {
                ids.formUnion(candidate.parsed.relatedSessionIDs)
            }
        }
        sessions.append(contentsOf: indexedUnread.values.filter { !representedIDs.contains($0.id) })

        activeAgents.sort {
            if $0.startedAt == $1.startedAt {
                if $0.title == $1.title { return $0.id < $1.id }
                return $0.title < $1.title
            }
            return $0.startedAt > $1.startedAt
        }

        sessions.sort {
            if $0.isActive != $1.isActive {
                return $0.isActive
            }

            if $0.isActive, $1.isActive {
                let leftStartedAt = $0.activeStartedAt ?? .distantPast
                let rightStartedAt = $1.activeStartedAt ?? .distantPast
                if leftStartedAt != rightStartedAt { return leftStartedAt > rightStartedAt }
                if $0.title == $1.title { return $0.id < $1.id }
                return $0.title < $1.title
            }

            if $0.isUnread != $1.isUnread {
                return $0.isUnread
            }

            let left = $0.lastEventAt ?? $0.updatedAt ?? .distantPast
            let right = $1.lastEventAt ?? $1.updatedAt ?? .distantPast
            if left == right {
                if $0.title == $1.title { return $0.id < $1.id }
                return $0.title < $1.title
            }
            return left > right
        }

        return CodexSnapshot(
            activeAgents: activeAgents,
            sessions: sessions,
            recentSessions: includeRecent ? recentChats(from: sessions, projects: projects, titles: chatTitles, now: now) : [],
            usage: latestUsage?.projected(at: now),
            generatedAt: now,
            lastError: lastError
        )
    }

    private func recentChats(
        from sessions: [CodexSession], projects: [String: CodexProject], titles: [String: String], now: Date
    ) -> [CodexSession] {
        let excluded = Set(sessions.filter(\.isVisibleInSessionMenu).map(\.id))
        let indexed: [CodexSession]
        if let selection = recentChatSelection, selection.excludedIDs == excluded,
           now >= selection.scannedAt, now.timeIntervalSince(selection.scannedAt) < Self.recentScanInterval {
            indexed = selection.sessions
        } else {
            indexed = sqlite.recentChats(excluding: excluded, projects: projects, titles: titles, limit: Self.recentChatLimit)
            recentChatSelection = RecentChatSelection(scannedAt: now, excludedIDs: excluded, sessions: indexed)
        }

        var candidates: [String: (session: CodexSession, completion: Date)] = [:]
        for session in sessions + indexed where !session.isSubagent && !excluded.contains(session.id) {
            guard let completion = session.lastCompletedAt, completion <= now, completion >= .distantPast,
                  candidates[session.id].map({ $0.completion <= completion }) ?? true else { continue }
            candidates[session.id] = (session, completion)
        }
        return candidates.values.sorted {
            if $0.completion == $1.completion { return $0.session.id < $1.session.id }
            return $0.completion > $1.completion
        }.prefix(Self.recentChatLimit).map(\.session)
    }

    private func collapseImportedAliases(_ candidates: [SnapshotCandidate]) -> [SnapshotCandidate] {
        let deduplicated = deduplicateCandidates(candidates)
        let candidatesByID = Dictionary(uniqueKeysWithValues: deduplicated.map { ($0.session.id, $0) })
        var suppressedIDs: Set<String> = []

        for candidate in deduplicated where candidate.session.isVisibleInSessionMenu {
            for alias in candidate.parsed.relatedSessionIDs where alias != candidate.session.id {
                guard let aliasedCandidate = candidatesByID[alias],
                      !aliasedCandidate.session.isActive,
                      shouldPrefer(candidate, over: aliasedCandidate)
                else {
                    continue
                }

                suppressedIDs.insert(alias)
            }
        }

        return deduplicated.filter { !suppressedIDs.contains($0.session.id) }
    }

    private func deduplicateCandidates(_ candidates: [SnapshotCandidate]) -> [SnapshotCandidate] {
        var candidatesByID: [String: SnapshotCandidate] = [:]

        for candidate in candidates {
            if let existing = candidatesByID[candidate.session.id] {
                if shouldPrefer(candidate, over: existing) {
                    candidatesByID[candidate.session.id] = candidate
                }
            } else {
                candidatesByID[candidate.session.id] = candidate
            }
        }

        return Array(candidatesByID.values)
    }

    private func shouldPrefer(_ candidate: SnapshotCandidate, over existing: SnapshotCandidate) -> Bool {
        if candidate.session.isActive != existing.session.isActive {
            return candidate.session.isActive
        }

        if candidate.session.isUnread != existing.session.isUnread {
            return candidate.session.isUnread
        }

        if candidate.sortDate != existing.sortDate {
            return candidate.sortDate > existing.sortDate
        }

        return candidate.session.rolloutPath > existing.session.rolloutPath
    }

    private func threadRecord(for record: ThreadRecord, parsed: ParsedRollout) -> ThreadRecord {
        let metadata = parsed.metadata
        let cwd = metadata?.cwd.nilIfEmpty ?? record.cwd
        let fallbackID = record.id
        let id = metadata?.id?.nilIfEmpty ?? fallbackID

        return ThreadRecord(
            id: id,
            title: sessionTitle(cwd: cwd, fallback: record.title),
            rolloutPath: record.rolloutPath,
            cwd: cwd,
            updatedAt: record.updatedAt
        )
    }

    private func sessionTitle(cwd: String, fallback: String) -> String {
        let cwd = cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cwd.isEmpty else { return fallback }

        let title = URL(fileURLWithPath: cwd).lastPathComponent
        return title.nilIfEmpty ?? fallback
    }

    private func threadRecords(unreadThreadIDs: Set<String>, now: Date) -> [ThreadRecord] {
        var selected = selectedSessionFiles(unreadThreadIDs: unreadThreadIDs, now: now)
        for path in activeRollouts.keys {
            let url = URL(fileURLWithPath: path)
            if let modifiedAt = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                selected[url] = modifiedAt
            }
        }

        return selected
            .map { (url: $0.key, modifiedAt: $0.value) }
            .sorted { $0.modifiedAt > $1.modifiedAt }
            .map { item in
                ThreadRecord(
                    id: Self.sessionID(from: item.url),
                    title: "Codex",
                    rolloutPath: item.url.path,
                    cwd: "",
                    updatedAt: item.modifiedAt
                )
            }
    }

    private func selectedSessionFiles(unreadThreadIDs: Set<String>, now: Date) -> [URL: Date] {
        if let selection = sessionSelection,
           now >= selection.scannedAt,
           now.timeIntervalSince(selection.scannedAt) < sessionDiscoveryInterval,
           selection.threadLimit == threadLimit,
           selection.unreadThreadIDs == unreadThreadIDs {
            return selection.files
        }

        let files = sessionFiles()
        var selected: [URL: Date] = [:]
        for item in files.sorted(by: { $0.modifiedAt > $1.modifiedAt }).prefix(threadLimit) {
            selected[item.url] = item.modifiedAt
        }
        for item in files where unreadThreadIDs.contains(Self.sessionID(from: item.url)) {
            selected[item.url] = item.modifiedAt
        }
        sessionSelection = SessionSelection(
            scannedAt: now,
            threadLimit: threadLimit,
            unreadThreadIDs: unreadThreadIDs,
            files: selected
        )
        return selected
    }

    private func sessionFiles() -> [SessionFileRecord] {
        let sessions = codexHome.appendingPathComponent("sessions")
        guard let enumerator = fileManager.enumerator(
            at: sessions,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var files: [(url: URL, modifiedAt: Date)] = []
        for case let url as URL in enumerator where url.pathExtension == "jsonl" {
            let modifiedAt = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            files.append((url, modifiedAt))
        }

        return files
    }

    private func laterDate(_ left: Date?, _ right: Date?) -> Date? {
        switch (left, right) {
        case let (left?, right?):
            return max(left, right)
        case let (left?, nil):
            return left
        case let (nil, right?):
            return right
        case (nil, nil):
            return nil
        }
    }

    private static func sessionID(from url: URL) -> String {
        let fileName = url.deletingPathExtension().lastPathComponent
        guard fileName.count >= 36 else { return fileName }

        let suffix = String(fileName.suffix(36))
        return isUUIDLike(suffix) ? suffix : fileName
    }

    private static func isUUIDLike(_ value: String) -> Bool {
        let scalars = Array(value.unicodeScalars)
        guard scalars.count == 36 else { return false }

        for index in [8, 13, 18, 23] where scalars[index] != "-" {
            return false
        }

        return scalars.enumerated().allSatisfy { index, scalar in
            if [8, 13, 18, 23].contains(index) {
                return true
            }

            return CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains(scalar)
        }
    }

    private func parseCached(path: String) -> ParsedRollout? {
        guard let attributes = try? fileManager.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let modifiedAt = attributes[.modificationDate] as? Date,
              let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
              let volumeNumber = (attributes[.systemNumber] as? NSNumber)?.uint64Value,
              let size = (attributes[.size] as? NSNumber)?.uint64Value
        else {
            return nil
        }

        let previous = cache[path].flatMap { cached in
            cached.fileNumber == fileNumber && cached.volumeNumber == volumeNumber ? cached : nil
        }

        if let previous, previous.modifiedAt == modifiedAt, previous.size == size {
            return previous.parsed
        }

        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
            defer { try? handle.close() }

            var completeState = RolloutParser.State()
            var offset: UInt64 = 0
            var boundary = Data()
            if let previous, size > previous.size, !previous.boundary.isEmpty {
                try handle.seek(toOffset: previous.completeOffset - UInt64(previous.boundary.count))
                if try handle.read(upToCount: previous.boundary.count) == previous.boundary {
                    completeState = previous.completeState
                    offset = previous.completeOffset
                    boundary = previous.boundary
                }
            }

            try handle.seek(toOffset: offset)
            guard let remaining = Int(exactly: size - offset) else { return nil }
            let data = try handle.read(upToCount: remaining) ?? Data()
            guard data.count == remaining, String(data: data, encoding: .utf8) != nil else { return nil }

            // A final line without a newline can be shown if valid, then read again when the file grows.
            let completeEnd = data.lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex
            let completeLines = data[..<completeEnd]
            for line in completeLines.split(separator: 0x0A) {
                parser.append(line, to: &completeState)
            }

            var current = completeState
            if completeEnd < data.endIndex {
                parser.append(data[completeEnd...], to: &current)
            }

            let boundarySize = 256
            let suffix = completeLines.suffix(boundarySize)
            let parsed = current.parsed(path: path)
            cache[path] = CachedRollout(
                fileNumber: fileNumber,
                volumeNumber: volumeNumber,
                modifiedAt: modifiedAt,
                size: size,
                completeState: completeState,
                completeOffset: offset + UInt64(completeLines.count),
                boundary: boundary.suffix(boundarySize - suffix.count) + suffix,
                parsed: parsed
            )
            return parsed
        } catch {
            return nil
        }
    }
}
