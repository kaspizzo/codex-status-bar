import Foundation

public struct CodexBarDisplayOptions: Equatable, Sendable {
    public let showTimer: Bool
    public let showFiveHourUsage: Bool
    public let showWeeklyUsage: Bool

    public init(
        showTimer: Bool = true,
        showFiveHourUsage: Bool = true,
        showWeeklyUsage: Bool = true
    ) {
        self.showTimer = showTimer
        self.showFiveHourUsage = showFiveHourUsage
        self.showWeeklyUsage = showWeeklyUsage
    }
}

public struct CodexBarDisplayState: Equatable, Sendable {
    public let title: String
    public let animatesIcon: Bool
    public let statusDot: CodexBarStatusDot?

    public init(title: String, animatesIcon: Bool, statusDot: CodexBarStatusDot? = nil) {
        self.title = title
        self.animatesIcon = animatesIcon
        self.statusDot = statusDot
    }
}

public enum CodexBarStatusDot: Equatable, Sendable {
    case approval
    case unread
}

public struct CodexSessionMenuRow: Equatable, Sendable {
    public let id: String
    public let title: String
    public let clientBadge: String?
    public let timeText: String
    public let statusTooltip: String?
    public let isActive: Bool
    public let isUnread: Bool
    public let threadURL: URL?

    public init(
        id: String,
        title: String,
        clientBadge: String?,
        timeText: String,
        statusTooltip: String?,
        isActive: Bool,
        isUnread: Bool,
        threadURL: URL?
    ) {
        self.id = id
        self.title = title
        self.clientBadge = clientBadge
        self.timeText = timeText
        self.statusTooltip = statusTooltip
        self.isActive = isActive
        self.isUnread = isUnread
        self.threadURL = threadURL
    }
}

public struct CodexSessionMenuSection {
    public let id: String
    public let title: String?
    public var sessions: [CodexSession]
}

public enum CodexBarPresentation {
    public static func displayState(
        snapshot: CodexSnapshot,
        options: CodexBarDisplayOptions = CodexBarDisplayOptions(),
        now: Date
    ) -> CodexBarDisplayState {
        let activeAgents = snapshot.activeAgents
        let unreadSessions = snapshot.sessions.filter { $0.isUnread && $0.isVisibleInSessionMenu }
        let unreadDot: CodexBarStatusDot? = unreadSessions.isEmpty ? nil : .unread
        let inactiveUnread = unreadSessions.filter { !$0.isActive && !$0.isWaitingForInput }
        let finishedCount = inactiveUnread.filter(\.didCompleteLastTask).count
        let otherUnreadCount = inactiveUnread.count - finishedCount
        let runningCount = activeAgents.filter(shouldAnimateActiveAgent).count
        let inputCount = activeAgents.filter { isUserInputLabel($0.label) }.count
        let approvalCount = activeAgents.filter { isApprovalLabel($0.label) }.count
        let parts = [
            (runningCount, "running"),
            (finishedCount, "finished"),
            (inputCount, inputCount == 1 ? "needs input" : "need input"),
            (approvalCount, approvalCount == 1 ? "needs approval" : "need approval"),
            (otherUnreadCount, "unread"),
        ].compactMap { count, label in count > 0 ? "\(count) \(label)" : nil }

        if parts.count > 1 {
            let summary = parts.joined(separator: " · ")
            let title = activeAgents.map(\.startedAt).max().map {
                activeTitle(summary, since: $0, now: now, showTimer: options.showTimer)
            } ?? summary
            return CodexBarDisplayState(
                title: title,
                animatesIcon: runningCount > 0,
                statusDot: unreadDot ?? (approvalCount > 0 ? .approval : nil)
            )
        }

        if let approvalAgent = approvalPriorityAgent(from: activeAgents) {
            return CodexBarDisplayState(
                title: activeTitle("Awaiting approval", since: approvalAgent.startedAt, now: now, showTimer: options.showTimer),
                animatesIcon: runningCount > 0,
                statusDot: unreadDot ?? .approval
            )
        }

        if activeAgents.count == 1, let agent = activeAgents.first {
            return CodexBarDisplayState(
                title: activeTitle(shortStatusLabel(agent.label), since: agent.startedAt, now: now, showTimer: options.showTimer),
                animatesIcon: runningCount > 0,
                statusDot: unreadDot
            )
        }

        if activeAgents.count > 1 {
            let youngestStart = activeAgents.map(\.startedAt).max() ?? now
            let anyAgentWorking = runningCount > 0
            let status = anyAgentWorking ? "\(activeAgents.count) agents running" : "\(activeAgents.count) waiting"
            return CodexBarDisplayState(
                title: activeTitle(status, since: youngestStart, now: now, showTimer: options.showTimer),
                animatesIcon: anyAgentWorking,
                statusDot: unreadDot
            )
        }

        let usage = compactMenuBarUsage(snapshot.usage, options: options)
        if let unread = parts.first {
            let title = usage.isEmpty ? unread : "\(unread) \(usage)"
            return CodexBarDisplayState(title: title, animatesIcon: false, statusDot: .unread)
        }

        return CodexBarDisplayState(title: usage.isEmpty ? "Idle" : usage, animatesIcon: false)
    }

    private static func approvalPriorityAgent(from activeAgents: [ActiveAgent]) -> ActiveAgent? {
        activeAgents
            .filter { isApprovalLabel($0.label) }
            .max {
                if $0.startedAt == $1.startedAt { return $0.title > $1.title }
                return $0.startedAt < $1.startedAt
            }
    }

    private static func shouldAnimateActiveAgent(_ agent: ActiveAgent) -> Bool {
        !isApprovalLabel(agent.label) && !isUserInputLabel(agent.label)
    }

    public static func compactMenuBarUsage(
        _ usage: UsageSnapshot?,
        options: CodexBarDisplayOptions
    ) -> String {
        var parts: [String] = []

        if options.showFiveHourUsage {
            let percent = usage?.primary.map { UsageFormatter.percent($0.leftPercent) } ?? "--"
            parts.append("\(percent) (5h)")
        }

        if options.showWeeklyUsage {
            let percent = usage?.secondary.map { UsageFormatter.percent($0.leftPercent) } ?? "--"
            parts.append("\(percent) (7d)")
        }

        return parts.joined(separator: " · ")
    }

    public static func activeTitle(
        _ status: String,
        since start: Date,
        now: Date,
        showTimer: Bool
    ) -> String {
        guard showTimer else { return status }
        return "\(status) \(elapsedText(since: start, now: now))"
    }

    public static func elapsedText(since start: Date, now: Date) -> String {
        guard let elapsed = Int(exactly: now.timeIntervalSince(start).rounded(.towardZero)) else {
            return "--"
        }
        let seconds = max(0, elapsed)
        if seconds >= 3_600 {
            let hours = seconds / 3_600
            let minutes = (seconds % 3_600) / 60
            return "\(hours)h \(minutes)m"
        }
        if seconds >= 60 {
            let minutes = seconds / 60
            let remainder = seconds % 60
            return "\(minutes)m \(remainder)s"
        }
        return "\(seconds)s"
    }

    public static func isApprovalLabel(_ label: String) -> Bool {
        let lowercased = label.lowercased()
        return lowercased.contains("permission") ||
            lowercased.contains("approval") ||
            lowercased.contains("approve") ||
            lowercased.contains("authorization")
    }

    public static func isUserInputLabel(_ label: String) -> Bool {
        switch singleLine(label) {
        case "Waiting for input", "Needs input":
            return true
        default:
            return false
        }
    }

    public static func shortStatusLabel(_ label: String) -> String {
        switch singleLine(label) {
        case "Thinking...", "Reasoning":
            return "Thinking"
        case "Writing update",
             "Reviewing output", "Reviewing edits", "Reviewing data", "Reading results",
             "Checking app", "Checking goal",
             "Inspecting image",
             "Compacting context":
            return "Working"
        case "Applying settings":
            return "Settings"
        case "Rolling back":
            return "Rolling back"
        case "Searching web":
            return "Web search"
        case "Searching tools":
            return "Tool search"
        case "Searching files":
            return "Searching"
        case "Viewing image":
            return "Viewing"
        case "Creating image":
            return "Image"
        case "Sending input":
            return "Writing"
        case "Running JS":
            return "Running JS"
        case "Reading email":
            return "Email"
        case "Querying data":
            return "Querying"
        case "Waiting for input", "Needs input":
            return "Waiting for input"
        case "Using tools":
            return "Using tools"
        default:
            return singleLine(label)
        }
    }

    public static func visibleMenuSessions(
        snapshot: CodexSnapshot,
        limit: Int
    ) -> [CodexSession] {
        Array(snapshot.sessions.filter(\.isVisibleInSessionMenu).prefix(limit))
    }

    public static func sessionSections(
        snapshot: CodexSnapshot,
        limit: Int,
        groupByProject: Bool
    ) -> [CodexSessionMenuSection] {
        let sessions = groupByProject
            ? snapshot.sessions.filter(\.isVisibleInSessionMenu)
            : visibleMenuSessions(snapshot: snapshot, limit: limit)
        guard !sessions.isEmpty else { return [] }
        guard groupByProject else {
            return [CodexSessionMenuSection(id: "sessions", title: nil, sessions: sessions)]
        }

        var sections: [CodexSessionMenuSection] = []
        var indices: [String: Int] = [:]
        for session in sessions {
            let (id, title) = projectSection(for: session)
            if let index = indices[id] {
                sections[index].sessions.append(session)
            } else {
                indices[id] = sections.count
                sections.append(CodexSessionMenuSection(id: id, title: title, sessions: [session]))
            }
        }
        return sections
    }

    public static func projectName(for session: CodexSession) -> String {
        projectSection(for: session).title
    }

    private static func projectSection(for session: CodexSession) -> (id: String, title: String) {
        if let project = session.project, let name = singleLine(project.name).nilIfEmpty {
            return ("project:\(project.id)", name)
        }
        if session.cwd.hasPrefix("/") {
            let directory = URL(fileURLWithPath: session.cwd).standardizedFileURL
            return ("folder:\(directory.path)", directory.lastPathComponent.nilIfEmpty ?? directory.path)
        }
        return ("no-project", "No project")
    }

    public static func chatTitle(for session: CodexSession) -> String {
        session.chatTitle.flatMap { singleLine($0).nilIfEmpty } ?? "Untitled chat"
    }

    public static func sessionActivityText(for session: CodexSession, now: Date) -> String {
        if let status = session.statusLabel, isApprovalLabel(status) {
            return "Needs approval"
        }
        if session.isWaitingForInput {
            return "Needs input"
        }
        guard let start = session.activeStartedAt else { return "" }
        let elapsed = elapsedText(since: start, now: now)
        return elapsed == "--" ? "Running" : "Running · \(elapsed)"
    }

    public static func sessionRows(
        snapshot: CodexSnapshot,
        limit: Int
    ) -> [CodexSessionMenuRow] {
        visibleMenuSessions(snapshot: snapshot, limit: limit).map { session in
            CodexSessionMenuRow(
                id: session.id,
                title: session.title,
                clientBadge: session.client?.rawValue,
                timeText: sessionActivityText(for: session, now: snapshot.generatedAt),
                statusTooltip: session.statusLabel,
                isActive: session.isActive,
                isUnread: session.isUnread,
                threadURL: threadURL(for: session)
            )
        }
    }

    private static func threadURL(for session: CodexSession) -> URL? {
        guard session.client == .app else { return nil }
        return codexThreadURL(for: session.id)
    }

    public static func codexThreadURL(for sessionID: String) -> URL? {
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "threads"
        components.path = "/\(sessionID)"
        return components.url
    }

    public static func truncate(_ value: String, limit: Int) -> String {
        let value = singleLine(value)
        guard value.count > limit else { return value }
        return String(value.prefix(max(0, limit - 3))) + "..."
    }

    public static func singleLine(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
