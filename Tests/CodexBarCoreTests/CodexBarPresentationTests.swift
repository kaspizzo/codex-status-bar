import Foundation
import Testing
@testable import CodexBarCore

@Suite
struct CodexBarPresentationTests {
    @Test
    func idleDisplayShowsConfiguredUsageWindows() {
        let snapshot = CodexSnapshot(
            activeAgents: [],
            usage: usage(primaryUsed: 12, secondaryUsed: 46),
            generatedAt: date("2026-06-24T20:00:00.000Z"),
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(
            snapshot: snapshot,
            options: CodexBarDisplayOptions(showTimer: true, showFiveHourUsage: true, showWeeklyUsage: true),
            now: snapshot.generatedAt
        )

        #expect(state.title == "88% (5h) · 54% (7d)")
        #expect(state.animatesIcon == false)
        #expect(CodexBarPresentation.compactMenuBarUsage(
            snapshot.usage, options: .init(showWeeklyUsage: false)
        ) == "88% (5h)")
        #expect(CodexBarPresentation.compactMenuBarUsage(
            snapshot.usage, options: .init(showFiveHourUsage: false)
        ) == "54% (7d)")
    }

    @Test
    func idleDisplayFallsBackToIdleWhenUsageWindowsAreHidden() {
        let snapshot = CodexSnapshot.empty(now: date("2026-06-24T20:00:00.000Z"))

        let state = CodexBarPresentation.displayState(
            snapshot: snapshot,
            options: CodexBarDisplayOptions(showTimer: true, showFiveHourUsage: false, showWeeklyUsage: false),
            now: snapshot.generatedAt
        )

        #expect(state.title == "Idle")
        #expect(state.animatesIcon == false)
    }

    @Test
    func idleDisplayShowsUnavailableUsagePlaceholders() {
        let snapshot = CodexSnapshot.empty(now: date("2026-06-24T20:00:00.000Z"))

        let state = CodexBarPresentation.displayState(
            snapshot: snapshot,
            options: CodexBarDisplayOptions(showTimer: true, showFiveHourUsage: true, showWeeklyUsage: true),
            now: snapshot.generatedAt
        )

        #expect(state.title == "-- (5h) · -- (7d)")
        #expect(state.animatesIcon == false)
    }

    @Test
    func singleActiveAgentShowsShortStatusTimerAndAnimation() {
        let now = date("2026-06-24T20:01:05.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(label: "Running command", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "Running command 1m 5s")
        #expect(state.animatesIcon == true)
    }

    @Test
    func approvalAgentShowsDotAndDoesNotAnimate() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(label: "Waiting for approval", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "Awaiting approval 2m 0s")
        #expect(state.animatesIcon == false)
        #expect(state.statusDot == .approval)
    }

    @Test
    func waitingForInputDoesNotShowAsApproval() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(label: "Waiting for input", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "Waiting for input 2m 0s")
        #expect(state.animatesIcon == false)
        #expect(state.statusDot == nil)
    }

    @Test
    func needsInputAliasShowsAsWaitingForInput() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(label: "Needs input", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "Waiting for input 2m 0s")
        #expect(state.animatesIcon == false)
        #expect(state.statusDot == nil)
    }

    @Test
    func mixedStatusShowsRunningAgentsAlongsideApproval() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(id: "one", label: "Waiting for approval", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
                activeAgent(id: "two", label: "Running command", startedAt: date("2026-06-24T20:01:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "1 running · 1 needs approval 1m 0s")
        #expect(state.animatesIcon == true)
        #expect(state.statusDot == .approval)
    }

    @Test
    func mixedStatusShowsRunningFinishedAndInputWithoutCountingTheSameChatTwice() {
        let now = date("2026-06-24T20:02:00.000Z")
        let active = (1...3).map {
            activeAgent(id: "runner-\($0)", label: "Editing", startedAt: now, lastEventAt: now)
        } + [activeAgent(id: "input", label: "Waiting for input", startedAt: now, lastEventAt: now)]
        let sessions = [
            session(id: "done", title: "Done", client: .app, activeStartedAt: nil, isUnread: true, didCompleteLastTask: true),
            session(id: "input", title: "Input", client: .app, activeStartedAt: now, statusLabel: "Waiting for input", isUnread: true),
            session(id: "read", title: "Read", client: .app, activeStartedAt: nil, isUnread: false, didCompleteLastTask: true),
        ]
        let snapshot = CodexSnapshot(activeAgents: active, sessions: sessions, usage: nil, generatedAt: now, lastError: nil)

        let state = CodexBarPresentation.displayState(snapshot: snapshot, options: .init(showTimer: false), now: now)
        #expect(state.title == "3 running · 1 finished · 1 needs input")
        #expect(state.animatesIcon == true)
        #expect(state.statusDot == .unread)
    }

    @Test
    func multipleWaitingInputAgentsDoNotAnimateAsRunning() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(id: "one", label: "Waiting for input", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
                activeAgent(id: "two", label: "Waiting for input", startedAt: date("2026-06-24T20:01:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "2 waiting 1m 0s")
        #expect(state.animatesIcon == false)
        #expect(state.statusDot == nil)
    }

    @Test
    func multipleActiveAgentsShowCountAndNewestTimer() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(id: "one", label: "Editing", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
                activeAgent(id: "two", label: "Running command", startedAt: date("2026-06-24T20:01:00.000Z"), lastEventAt: now),
                activeAgent(id: "three", label: "Searching web", startedAt: date("2026-06-24T20:01:30.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "3 agents running 30s")
        #expect(state.animatesIcon == true)
        #expect(state.statusDot == nil)
    }

    @Test
    func activeTimerCanBeHidden() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [
                activeAgent(id: "one", label: "Editing", startedAt: date("2026-06-24T20:00:00.000Z"), lastEventAt: now),
                activeAgent(id: "two", label: "Running command", startedAt: date("2026-06-24T20:01:00.000Z"), lastEventAt: now),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(
            snapshot: snapshot,
            options: CodexBarDisplayOptions(showTimer: false),
            now: now
        )

        #expect(state.title == "2 agents running")
        #expect(state.animatesIcon == true)
    }

    @Test
    func idleDisplayShowsUnreadCountBeforeConfiguredUsage() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [],
            sessions: [
                session(id: "unread-1", title: "unread", client: .app, activeStartedAt: nil, isUnread: true),
                session(id: "read-idle", title: "read", client: .app, activeStartedAt: nil, isUnread: false),
            ],
            usage: usage(primaryUsed: 12, secondaryUsed: 46),
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(snapshot: snapshot, now: now)

        #expect(state.title == "1 unread 88% (5h) · 54% (7d)")
        #expect(state.animatesIcon == false)
        #expect(state.statusDot == .unread)
    }

    @Test
    func idleUnreadDisplayCanHideUsage() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [],
            sessions: [
                session(id: "unread-1", title: "unread", client: .app, activeStartedAt: nil, isUnread: true),
                session(id: "unread-2", title: "unread 2", client: .cli, activeStartedAt: nil, isUnread: true),
            ],
            usage: usage(primaryUsed: 12, secondaryUsed: 46),
            generatedAt: now,
            lastError: nil
        )

        let state = CodexBarPresentation.displayState(
            snapshot: snapshot,
            options: CodexBarDisplayOptions(showFiveHourUsage: false, showWeeklyUsage: false),
            now: now
        )

        #expect(state.title == "2 unread")
        #expect(state.animatesIcon == false)
        #expect(state.statusDot == .unread)
    }

    @Test
    func sessionRowsIncludeOnlyActiveOrUnreadSessionsUpToLimit() {
        let now = date("2026-06-24T20:02:00.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [],
            sessions: [
                session(id: "active-1", title: "active", client: .app, activeStartedAt: date("2026-06-24T20:00:00.000Z"), isUnread: false),
                session(id: "read-idle", title: "read", client: .app, activeStartedAt: nil, isUnread: false),
                session(id: "unread-1", title: "unread", client: .ide, activeStartedAt: nil, isUnread: true),
                session(id: "active-2", title: "active 2", client: .cli, activeStartedAt: date("2026-06-24T20:01:00.000Z"), isUnread: false),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let rows = CodexBarPresentation.sessionRows(snapshot: snapshot, limit: 2)

        #expect(rows.map(\.id) == ["active-1", "unread-1"])
        #expect(rows.map(\.clientBadge) == ["APP", "IDE"] as [String?])
    }

    @Test
    func sessionRowsExposeElapsedTimeTooltipAndAppDeepLink() {
        let now = date("2026-06-24T21:02:05.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [],
            sessions: [
                session(
                    id: "019f08b4-91be-7091-bdb3-c92e769787e4",
                    title: "codex-bar",
                    client: .app,
                    activeStartedAt: date("2026-06-24T20:00:00.000Z"),
                    statusLabel: "Running command",
                    isUnread: false
                ),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let row = CodexBarPresentation.sessionRows(snapshot: snapshot, limit: 6).first

        #expect(row?.title == "codex-bar")
        #expect(row?.clientBadge == "APP")
        #expect(row?.timeText == "Running · 1h 2m")
        #expect(row?.statusTooltip == "Running command")
        #expect(row?.isActive == true)
        #expect(row?.isUnread == false)
        #expect(row?.threadURL?.absoluteString == "codex://threads/019f08b4-91be-7091-bdb3-c92e769787e4")
    }

    @Test
    func sessionRowsShowActivityIndependentlyOfUnreadStatus() {
        let now = date("2026-06-24T20:02:14.000Z")
        let started = date("2026-06-24T20:00:00.000Z")
        let sessions = [
            session(id: "running", title: "Running", client: .app, activeStartedAt: started, isUnread: false),
            session(id: "unread", title: "Unread", client: .app, activeStartedAt: nil, isUnread: true),
            session(id: "both", title: "Both", client: .app, activeStartedAt: started, isUnread: true),
            session(id: "input", title: "Input", client: .app, activeStartedAt: started,
                    statusLabel: "Waiting for input", isUnread: true),
            session(id: "approval", title: "Approval", client: .app, activeStartedAt: started,
                    statusLabel: "Waiting for approval", isUnread: false),
        ]
        let snapshot = CodexSnapshot(activeAgents: [], sessions: sessions, usage: nil, generatedAt: now, lastError: nil)

        let rows = CodexBarPresentation.sessionRows(snapshot: snapshot, limit: 6)
        #expect(rows.map(\.timeText) == ["Running · 2m 14s", "", "Running · 2m 14s", "Needs input", "Needs approval"])
        #expect(rows.map(\.isUnread) == [false, true, true, true, false])
    }

    @Test
    func sessionRowsDoNotExposeDeepLinksForCliOrIdeSessions() {
        let now = date("2026-06-24T21:02:05.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [],
            sessions: [
                session(
                    id: "cli-thread",
                    title: "cli",
                    client: .cli,
                    activeStartedAt: date("2026-06-24T20:00:00.000Z"),
                    isUnread: false
                ),
                session(
                    id: "ide-thread",
                    title: "ide",
                    client: .ide,
                    activeStartedAt: nil,
                    isUnread: true
                ),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let rows = CodexBarPresentation.sessionRows(snapshot: snapshot, limit: 6)

        #expect(rows.map(\.clientBadge) == ["CLI", "IDE"] as [String?])
        #expect(rows.map(\.threadURL) == [nil, nil])
    }

    @Test
    func sessionRowsOmitUnknownClientBadges() {
        let now = date("2026-06-24T21:02:05.000Z")
        let snapshot = CodexSnapshot(
            activeAgents: [],
            sessions: [
                session(
                    id: "unknown-thread",
                    title: "unknown",
                    client: nil,
                    activeStartedAt: date("2026-06-24T20:00:00.000Z"),
                    isUnread: false
                ),
            ],
            usage: nil,
            generatedAt: now,
            lastError: nil
        )

        let row = CodexBarPresentation.sessionRows(snapshot: snapshot, limit: 6).first

        #expect(row?.clientBadge == nil)
        #expect(row?.threadURL == nil)
    }

    @Test
    func shortStatusLabelsMatchMenuBarCopy() {
        #expect(CodexBarPresentation.shortStatusLabel("Thinking...") == "Thinking")
        #expect(CodexBarPresentation.shortStatusLabel("Reasoning") == "Thinking")
        #expect(CodexBarPresentation.shortStatusLabel("Writing update") == "Working")
        #expect(CodexBarPresentation.shortStatusLabel("Searching web") == "Web search")
        #expect(CodexBarPresentation.shortStatusLabel("Searching tools") == "Tool search")
        #expect(CodexBarPresentation.shortStatusLabel("Viewing image") == "Viewing")
        #expect(CodexBarPresentation.shortStatusLabel("Creating image") == "Image")
        #expect(CodexBarPresentation.shortStatusLabel("Applying settings") == "Settings")
        #expect(CodexBarPresentation.shortStatusLabel("Rolling back") == "Rolling back")
        #expect(CodexBarPresentation.shortStatusLabel("Waiting for input") == "Waiting for input")
        #expect(CodexBarPresentation.shortStatusLabel("Needs input") == "Waiting for input")
        #expect(CodexBarPresentation.shortStatusLabel("  Custom\nstatus  ") == "Custom status")
    }

    @Test
    func elapsedTimeClampsFutureStartsToZero() {
        #expect(
            CodexBarPresentation.elapsedText(
                since: date("2026-06-24T20:00:05.000Z"),
                now: date("2026-06-24T20:00:00.000Z")
            ) == "0s"
        )
    }

    @Test
    func truncateCompactsWhitespaceBeforeCutting() {
        #expect(CodexBarPresentation.truncate("Data:\nreally   long   failure message", limit: 18) == "Data: really lo...")
    }

    @Test
    func projectSectionsKeepVisibleChatsTogetherInActivityOrder() {
        let now = date("2026-06-24T20:01:00.000Z")
        let project = CodexProject(id: "project", name: "Assigned project")
        let sessions = [
            session(id: "active", title: "worktree", client: .app, activeStartedAt: now, isUnread: false,
                    chatTitle: "Review changes", project: project),
            session(id: "fallback", title: "another-folder", client: .cli, activeStartedAt: nil, isUnread: true),
            session(id: "unread", title: "other-worktree", client: .app, activeStartedAt: nil, isUnread: true,
                    chatTitle: "Check tests", project: project),
            session(id: "waiting", title: "worktree", client: .app, activeStartedAt: nil, statusLabel: "Waiting for input",
                    isUnread: false, chatTitle: "Choose an option", project: project),
            session(id: "hidden", title: "archive", client: .app, activeStartedAt: nil, isUnread: false, project: project),
        ]
        let snapshot = CodexSnapshot(activeAgents: [], sessions: sessions, usage: nil, generatedAt: now, lastError: nil)

        let sections = CodexBarPresentation.sessionSections(snapshot: snapshot, limit: 2, groupByProject: true)
        #expect(sections.compactMap(\.title) == ["Assigned project", "another-folder"])
        #expect(sections.map { $0.sessions.map(\.id) } == [["active", "unread", "waiting"], ["fallback"]])
        #expect(sections.first?.sessions.map(CodexBarPresentation.chatTitle(for:)) == ["Review changes", "Check tests", "Choose an option"])
        #expect(CodexBarPresentation.chatTitle(for: sessions[1]) == "Untitled chat")

        let flat = CodexBarPresentation.sessionSections(snapshot: snapshot, limit: 2, groupByProject: false)
        #expect(flat.count == 1)
        #expect(flat.first?.title == nil)
        #expect(flat.first?.sessions.map(\.id) == ["active", "fallback"])
    }

    private func usage(primaryUsed: Double, secondaryUsed: Double) -> UsageSnapshot {
        UsageSnapshot(
            primary: UsageWindow(label: "5h", usedPercent: primaryUsed, windowMinutes: 300, resetsAt: nil),
            secondary: UsageWindow(label: "week", usedPercent: secondaryUsed, windowMinutes: 10080, resetsAt: nil),
            planType: "pro",
            capturedAt: date("2026-06-24T20:00:00.000Z")
        )
    }

    private func activeAgent(
        id: String = "thread-1",
        label: String,
        startedAt: Date,
        lastEventAt: Date
    ) -> ActiveAgent {
        ActiveAgent(
            id: id,
            title: "codex-bar",
            cwd: "/tmp/codex-bar",
            label: label,
            startedAt: startedAt,
            lastEventAt: lastEventAt
        )
    }

    private func session(
        id: String,
        title: String,
        client: CodexSessionClient?,
        activeStartedAt: Date?,
        statusLabel: String? = nil,
        isUnread: Bool,
        chatTitle: String? = nil,
        project: CodexProject? = nil,
        didCompleteLastTask: Bool = false
    ) -> CodexSession {
        CodexSession(
            id: id,
            title: title,
            rolloutPath: "/tmp/\(id).jsonl",
            cwd: "/tmp/\(title)",
            client: client,
            updatedAt: date("2026-06-24T20:00:00.000Z"),
            activeStartedAt: activeStartedAt,
            lastEventAt: date("2026-06-24T20:01:00.000Z"),
            statusLabel: statusLabel,
            isUnread: isUnread,
            chatTitle: chatTitle,
            project: project,
            didCompleteLastTask: didCompleteLastTask
        )
    }

    private func date(_ value: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value)!
    }
}
