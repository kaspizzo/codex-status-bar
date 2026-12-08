import AppKit
import CodexBarCore
import ServiceManagement

final class StatusBarController: NSObject, NSMenuDelegate {
    private enum DefaultsKey {
        static let groupSessionsByProject = "groupSessionsByProject"
        static let showRecentChats = "showRecentChats"
        static let showTimer = "showTimer"
        static let showFiveHourUsage = "showFiveHourUsage"
        static let showWeeklyUsage = "showWeeklyUsage"
        static let showUsageResets = "showUsageResets"
        static let iconColorMode = "iconColorMode"
        static let iconAnimationMode = "iconAnimationMode"
        static let didShowCodexAvailabilityCheck = "didShowCodexAvailabilityCheck"
        static let didOfferDisableCodexMenuBarIcon = "didOfferDisableCodexMenuBarIcon"
        static let didRegisterStartAtLoginByDefault = "didRegisterStartAtLoginByDefault"
    }

    private enum MenuLayout {
        static let maxWidth: CGFloat = 300
    }

    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let statusFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    private let reader = CodexStateReader(sessionDiscoveryInterval: 2)
    private let renderer = StatusIconRenderer()
    private let statusDotView = StatusDotView(color: StatusDotPalette.unread)
    private let codexConfigURL = CodexDesktopConfig.defaultConfigURL()
    private let readerQueue = DispatchQueue(label: "CodexBar.reader", qos: .utility)
    private let sessionMenuLimit = 6
    private let sessionSectionEnd = NSMenuItem.separator()
    private let pollInterval: TimeInterval = 1

    private var pollTimer: Timer?
    private var animationTimer: Timer?
    private var animationTimerMode: StatusIconAnimationMode?
    private var animationFrame = 0
    private var isLoading = false
    private var isMenuOpen = false
    private var groupsOpenMenuByProject = false
    private var snapshot = CodexSnapshot.empty()
    private var displayedTitle: String?
    private var displayedDot: CodexBarStatusDot?
    private var sessionRows: [String: SessionMenuItemView] = [:]
    private var sessionLayout: [[String]] = []

    private var groupSessionsByProject: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.groupSessionsByProject) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.groupSessionsByProject) }
    }

    private var showRecentChats: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.showRecentChats, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showRecentChats) }
    }

    private var showTimer: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.showTimer, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showTimer) }
    }

    private var showFiveHourUsage: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.showFiveHourUsage, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showFiveHourUsage) }
    }

    private var showWeeklyUsage: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.showWeeklyUsage, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showWeeklyUsage) }
    }

    private var showUsageResets: Bool {
        get { UserDefaults.standard.bool(forKey: DefaultsKey.showUsageResets, defaultValue: true) }
        set { UserDefaults.standard.set(newValue, forKey: DefaultsKey.showUsageResets) }
    }

    private var iconColorMode: StatusIconColorMode {
        get {
            let rawValue = UserDefaults.standard.string(forKey: DefaultsKey.iconColorMode) ?? StatusIconColorMode.system.rawValue
            return StatusIconColorMode(rawValue: rawValue) ?? .system
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.iconColorMode) }
    }

    private var iconAnimationMode: StatusIconAnimationMode {
        get {
            let rawValue = UserDefaults.standard.string(forKey: DefaultsKey.iconAnimationMode) ?? StatusIconAnimationMode.orbit.rawValue
            return StatusIconAnimationMode(rawValue: rawValue) ?? .orbit
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: DefaultsKey.iconAnimationMode) }
    }

    private var allowedAnimationMode: StatusIconAnimationMode {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? .off : iconAnimationMode
    }

    override init() {
        super.init()

        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.imageScaling = .scaleNone
        statusItem.button?.contentTintColor = nil
        statusItem.button?.font = statusFont
        statusItem.button?.alignment = .left
        statusItem.button?.cell?.alignment = .left
        statusItem.button?.cell?.lineBreakMode = .byTruncatingTail
        statusDotView.isHidden = true
        applyRoundedButtonChrome()

        render()
        loadSnapshot()

        let timer = Timer(timeInterval: pollInterval, repeats: true) { [weak self] _ in
            self?.loadSnapshot()
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
        pollTimer = timer

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            self?.runFirstLaunchChecks()
        }
    }

    private func runFirstLaunchChecks() {
        let status = CodexInstallDetector.detect()

        registerStartAtLoginByDefaultIfNeeded()

        if !UserDefaults.standard.bool(forKey: DefaultsKey.didShowCodexAvailabilityCheck, defaultValue: false) {
            UserDefaults.standard.set(true, forKey: DefaultsKey.didShowCodexAvailabilityCheck)
            showCodexAvailabilityAlertIfNeeded(status)
        }

        offerDisableCodexMenuBarIconIfNeeded(status)
    }

    private func registerStartAtLoginByDefaultIfNeeded() {
        guard !UserDefaults.standard.bool(forKey: DefaultsKey.didRegisterStartAtLoginByDefault, defaultValue: false) else {
            return
        }

        UserDefaults.standard.set(true, forKey: DefaultsKey.didRegisterStartAtLoginByDefault)

        do {
            switch SMAppService.mainApp.status {
            case .notRegistered, .notFound:
                try SMAppService.mainApp.register()
            case .enabled, .requiresApproval:
                return
            @unknown default:
                return
            }
        } catch {
            showAlert(
                message: "Could not enable Start at login",
                informativeText: error.localizedDescription,
                buttons: ["OK"]
            )
        }
    }

    private func showCodexAvailabilityAlertIfNeeded(_ status: CodexInstallStatus) {
        if !status.isInstalled {
            showAlert(
                message: "Codex is not installed",
                informativeText: "Codex Status Bar needs Codex Desktop, the Codex CLI, or an IDE extension to read local activity.",
                buttons: ["OK"]
            )
            return
        }

        guard !status.isRunning else { return }

        if status.desktopAppURL != nil {
            let response = showAlert(
                message: "Codex is not running",
                informativeText: "Open Codex so Codex Status Bar can show live local activity. Recent local sessions may still appear.",
                buttons: ["Open Codex", "Not Now"]
            )

            if response == .alertFirstButtonReturn {
                openCodex()
            }
        } else {
            showAlert(
                message: "Codex is not running",
                informativeText: "Start Codex from your CLI or IDE so Codex Status Bar can show live local activity.",
                buttons: ["OK"]
            )
        }
    }

    private func offerDisableCodexMenuBarIconIfNeeded(_ status: CodexInstallStatus) {
        guard let codexAppURL = status.desktopAppURL,
              !UserDefaults.standard.bool(forKey: DefaultsKey.didOfferDisableCodexMenuBarIcon, defaultValue: false),
              CodexDesktopConfig.menuBarIconEnabled(configURL: codexConfigURL)
        else {
            return
        }

        let response = showAlert(
            message: "Disable Codex's built-in menu bar icon?",
            informativeText: "Codex Status Bar already shows Codex activity in the menu bar, so disabling Codex's own icon prevents duplicate menu bar items.",
            buttons: ["Disable", "Not Now"]
        )

        guard response == .alertFirstButtonReturn else {
            UserDefaults.standard.set(true, forKey: DefaultsKey.didOfferDisableCodexMenuBarIcon)
            return
        }

        do {
            try CodexDesktopConfig.setMenuBarIconEnabled(false, configURL: codexConfigURL)
            UserDefaults.standard.set(true, forKey: DefaultsKey.didOfferDisableCodexMenuBarIcon)
            showCodexRelaunchPrompt(codexAppURL: codexAppURL)
        } catch {
            showAlert(
                message: "Could not update Codex's menu bar setting",
                informativeText: error.localizedDescription,
                buttons: ["OK"]
            )
        }
    }

    private func showCodexRelaunchPrompt(codexAppURL: URL) {
        let isCodexDesktopRunning = isCodexDesktopRunning()
        let response = showAlert(
            message: isCodexDesktopRunning ? "Relaunch Codex now?" : "Open Codex now?",
            informativeText: isCodexDesktopRunning
                ? "Codex Status Bar saved the setting. Relaunch Codex Desktop now to hide the duplicate menu bar icon, or do it later."
                : "Codex Status Bar saved the setting. Open Codex Desktop now to use the new menu bar setting, or do it later.",
            buttons: [isCodexDesktopRunning ? "Relaunch Now" : "Open Now", "Later"]
        )

        guard response == .alertFirstButtonReturn else { return }

        if isCodexDesktopRunning {
            relaunchCodex(at: codexAppURL)
        } else {
            openCodexApplication(at: codexAppURL)
        }
    }

    private func relaunchCodex(at appURL: URL) {
        let runningApplications = runningCodexDesktopApplications()
        guard !runningApplications.isEmpty else {
            openCodexApplication(at: appURL)
            return
        }

        var requestedTermination = false
        for application in runningApplications {
            requestedTermination = application.terminate() || requestedTermination
        }

        guard requestedTermination else {
            showAlert(
                message: "Could not relaunch Codex",
                informativeText: "Codex Status Bar could not ask Codex Desktop to quit. Quit and reopen Codex manually to apply the menu bar setting.",
                buttons: ["OK"]
            )
            return
        }

        openCodexAfterTermination(at: appURL, deadline: Date().addingTimeInterval(8))
    }

    private func openCodexAfterTermination(at appURL: URL, deadline: Date) {
        guard isCodexDesktopRunning() else {
            openCodexApplication(at: appURL)
            return
        }

        guard Date() < deadline else {
            showAlert(
                message: "Codex did not quit",
                informativeText: "Codex Status Bar asked Codex Desktop to quit, but it is still running. Quit and reopen Codex manually to apply the menu bar setting.",
                buttons: ["OK"]
            )
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.openCodexAfterTermination(at: appURL, deadline: deadline)
        }
    }

    private func isCodexDesktopRunning() -> Bool {
        !runningCodexDesktopApplications().isEmpty
    }

    private func runningCodexDesktopApplications() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { application in
            application.bundleIdentifier == "com.openai.codex"
        }
    }

    @discardableResult
    private func showAlert(message: String, informativeText: String, buttons: [String]) -> NSApplication.ModalResponse {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informativeText
        alert.alertStyle = .informational
        buttons.forEach { alert.addButton(withTitle: $0) }
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal()
    }

    private func loadSnapshot() {
        guard !isLoading else { return }
        isLoading = true
        let includeRecent = showRecentChats

        readerQueue.async { [reader, weak self] in
            let next = reader.loadSnapshot(includeRecent: includeRecent)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }

                self.snapshot = next
                self.isLoading = false
                self.render()
                self.refreshOpenSessionRows()
            }
        }
    }

    private func render() {
        let state = CodexBarPresentation.displayState(
            snapshot: snapshot,
            options: displayOptions(),
            now: Date()
        )
        let mode = state.animatesIcon ? allowedAnimationMode : .off
        updateAnimation(mode: mode)
        renderIcon(mode: mode)

        if displayedTitle != state.title || displayedDot != state.statusDot {
            displayedTitle = state.title
            displayedDot = state.statusDot
            applyTitle(state.title, statusDot: state.statusDot)
        }
    }

    private func renderIcon(mode: StatusIconAnimationMode) {
        guard let button = statusItem.button else { return }
        let image = renderer.image(
            frame: animationFrame,
            colorMode: iconColorMode,
            animationMode: mode
        )
        if button.image !== image {
            button.image = image
        }
    }

    private func updateAnimation(mode: StatusIconAnimationMode) {
        guard animationTimerMode != mode else { return }
        animationTimer?.invalidate()
        animationTimer = nil
        animationTimerMode = mode
        animationFrame = 0
        guard let interval = mode.frameInterval else { return }

        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            self?.animationFrame += 1
            self?.renderIcon(mode: mode)
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        animationTimer = timer
    }

    private func displayOptions() -> CodexBarDisplayOptions {
        CodexBarDisplayOptions(
            showTimer: showTimer,
            showFiveHourUsage: showFiveHourUsage,
            showWeeklyUsage: showWeeklyUsage
        )
    }

    private func applyTitle(_ title: String, statusDot: CodexBarStatusDot?) {
        guard let button = statusItem.button else { return }
        let title = singleLine(title).trimmingCharacters(in: .whitespacesAndNewlines)

        if title.isEmpty {
            button.imagePosition = .imageOnly
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            statusDotView.isHidden = true
            statusItem.length = 28
            return
        }

        if button.imagePosition != .imageLeading {
            button.imagePosition = .imageLeading
        }

        let buttonTitle = Self.buttonTitle(title, statusDot: statusDot)
        button.title = buttonTitle
        let imageWidth = button.image?.size.width ?? 18
        let length = max(48, ceil(Self.titleWidth(buttonTitle, font: statusFont) + imageWidth + 16))
        if statusItem.length != length {
            statusItem.length = length
        }
        button.layoutSubtreeIfNeeded()
        updateStatusDot(statusDot, in: button, font: statusFont)
    }

    private func updateStatusDot(_ statusDot: CodexBarStatusDot?, in button: NSStatusBarButton, font: NSFont) {
        guard let statusDot else {
            statusDotView.isHidden = true
            return
        }

        if statusDotView.superview !== button {
            button.addSubview(statusDotView)
        }
        statusDotView.update(color: StatusDotPalette.color(for: statusDot))
        let dotSize = statusDotView.intrinsicContentSize
        let buttonHeight = button.bounds.height > 0 ? button.bounds.height : NSStatusBar.system.thickness
        let titleRect = button.cell?.titleRect(forBounds: button.bounds) ?? button.bounds
        let spaceWidth = Self.titleWidth(" ", font: font)
        let dotSlotWidth = Self.titleWidth(Self.statusDotPlaceholder, font: font)
        statusDotView.frame = NSRect(
            x: titleRect.minX + spaceWidth + floor((dotSlotWidth - dotSize.width) / 2),
            y: floor((buttonHeight - dotSize.height) / 2),
            width: dotSize.width,
            height: dotSize.height
        )
        statusDotView.isHidden = false
    }

    private static let statusDotPlaceholder = "\u{2007}"

    private static func buttonTitle(_ title: String, statusDot: CodexBarStatusDot?) -> String {
        statusDot == nil ? " \(title)" : " \(Self.statusDotPlaceholder) \(title)"
    }

    private static func titleWidth(_ title: String, font: NSFont) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: font]).width
    }

    private func applyRoundedButtonChrome() {
        guard let button = statusItem.button else { return }
        button.layer?.masksToBounds = false
        button.wantsLayer = false
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        sessionRows.removeAll()
        groupsOpenMenuByProject = groupSessionsByProject

        if groupsOpenMenuByProject {
            sessionItems(for: currentSessionSections(), recent: recentSessions).forEach(menu.addItem)
            menu.addItem(sessionSectionEnd)
            addOpenCodexItem(to: menu)
            menu.addItem(.separator())
        } else {
            addOpenCodexItem(to: menu)
            menu.addItem(.separator())
            menu.addItem(disabledItem("Sessions"))
            sessionItems(for: currentSessionSections(), recent: recentSessions).forEach(menu.addItem)
            menu.addItem(sessionSectionEnd)
        }

        addStatusRows(to: menu)

        menu.addItem(.separator())
        addOptionsMenu(to: menu)

        menu.addItem(.separator())
        menu.addItem(disabledItem(versionTitle()))
        let quit = NSMenuItem(title: "Quit Codex Status Bar", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    func menuWillOpen(_ menu: NSMenu) {
        isMenuOpen = true
        refreshOpenSessionRows()
    }

    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        sessionRows.removeAll()
        sessionLayout.removeAll()
    }

    private func addOpenCodexItem(to menu: NSMenu) {
        let item = NSMenuItem(title: "Open Codex", action: #selector(openCodex), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
    }

    private func currentSessionSections() -> [CodexSessionMenuSection] {
        CodexBarPresentation.sessionSections(
            snapshot: snapshot,
            limit: sessionMenuLimit,
            groupByProject: groupsOpenMenuByProject
        )
    }

    private var recentSessions: [CodexSession] {
        showRecentChats ? snapshot.recentSessions : []
    }

    private func layout(for sections: [CodexSessionMenuSection], recent: [CodexSession]) -> [[String]] {
        let activity = sections.map { [$0.id, $0.title ?? ""] + $0.sessions.map(\.rolloutPath) }
        return recent.isEmpty ? activity : activity + [["recent"] + recent.map(\.rolloutPath)]
    }

    private func sessionItems(for sections: [CodexSessionMenuSection], recent: [CodexSession]) -> [NSMenuItem] {
        sessionLayout = layout(for: sections, recent: recent)
        let animatesActivity = allowedAnimationMode != .off
        var items = sections.isEmpty ? [disabledItem("No active or unread chats")] : []
        for section in sections {
            if let title = section.title {
                items.append(sectionHeading(title))
            }
            for session in section.sessions {
                items.append(sessionMenuItem(for: session, style: section.title == nil ? .flat : .grouped,
                                             animatesActivity: animatesActivity))
            }
        }
        if !recent.isEmpty {
            items.append(.separator())
            items.append(sectionHeading("Recent"))
            items.append(contentsOf: recent.map {
                sessionMenuItem(for: $0, style: .recent, animatesActivity: animatesActivity)
            })
        }
        return items
    }

    private func sectionHeading(_ title: String) -> NSMenuItem {
        let heading = disabledItem(title)
        heading.attributedTitle = NSAttributedString(
            string: heading.title,
            attributes: [.font: NSFont.systemFont(ofSize: 12, weight: .semibold)]
        )
        return heading
    }

    private func sessionMenuItem(
        for session: CodexSession, style: SessionMenuItemView.Style, animatesActivity: Bool
    ) -> NSMenuItem {
        let item = NSMenuItem()
        let view = SessionMenuItemView(
            width: MenuLayout.maxWidth,
            session: session,
            style: style,
            now: snapshot.generatedAt,
            animatesActivity: animatesActivity
        ) { [weak self, weak item] currentSession in
            item?.menu?.cancelTracking()
            self?.openCodexThread(currentSession)
        }
        item.view = view
        item.toolTip = session.statusLabel
        sessionRows[session.rolloutPath] = view
        return item
    }

    private func refreshOpenSessionRows() {
        guard isMenuOpen, let menu = statusItem.menu else { return }

        let sections = currentSessionSections()
        let recent = recentSessions
        guard layout(for: sections, recent: recent) == sessionLayout else {
            replaceSessionRows(in: menu, with: sections, recent: recent)
            return
        }

        let animatesActivity = allowedAnimationMode != .off
        for session in sections.flatMap(\.sessions) + recent {
            sessionRows[session.rolloutPath]?.update(session: session, now: snapshot.generatedAt, animatesActivity: animatesActivity)
        }
    }

    private func replaceSessionRows(in menu: NSMenu, with sections: [CodexSessionMenuSection], recent: [CodexSession]) {
        let startIndex = groupsOpenMenuByProject ? 0 : 3
        let endIndex = menu.index(of: sessionSectionEnd)
        guard endIndex >= startIndex else { return }

        if endIndex > startIndex {
            for index in stride(from: endIndex - 1, through: startIndex, by: -1) {
                menu.removeItem(at: index)
            }
        }

        sessionRows.removeAll()
        for (offset, item) in sessionItems(for: sections, recent: recent).enumerated() {
            menu.insertItem(item, at: startIndex + offset)
        }
    }

    private func addOptionsMenu(to menu: NSMenu) {
        let item = NSMenuItem(title: CodexBarMenuLayout.optionsTitle, action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        let appearance = NSMenuItem(title: CodexBarMenuLayout.appearanceTitle, action: nil, keyEquivalent: "")
        let appearanceMenu = NSMenu()
        appearance.submenu = appearanceMenu
        submenu.addItem(appearance)

        let projectItem = NSMenuItem(title: CodexBarMenuLayout.groupByProjectTitle, action: #selector(toggleProjectGrouping), keyEquivalent: "")
        projectItem.target = self
        projectItem.state = groupSessionsByProject ? .on : .off
        appearanceMenu.addItem(projectItem)

        let recentItem = NSMenuItem(title: CodexBarMenuLayout.showRecentChatsTitle, action: #selector(toggleRecentChats), keyEquivalent: "")
        recentItem.target = self
        recentItem.state = showRecentChats ? .on : .off
        appearanceMenu.addItem(recentItem)

        let timerItem = NSMenuItem(title: CodexBarMenuLayout.showTimerTitle, action: #selector(toggleTimer), keyEquivalent: "")
        timerItem.target = self
        timerItem.state = showTimer ? .on : .off
        appearanceMenu.addItem(timerItem)

        let fiveHourItem = NSMenuItem(title: CodexBarMenuLayout.showFiveHourUsageTitle, action: #selector(toggleFiveHourUsage), keyEquivalent: "")
        fiveHourItem.target = self
        fiveHourItem.state = showFiveHourUsage ? .on : .off
        appearanceMenu.addItem(fiveHourItem)

        let weeklyItem = NSMenuItem(title: CodexBarMenuLayout.showWeeklyUsageTitle, action: #selector(toggleWeeklyUsage), keyEquivalent: "")
        weeklyItem.target = self
        weeklyItem.state = showWeeklyUsage ? .on : .off
        appearanceMenu.addItem(weeklyItem)

        let resetItem = NSMenuItem(title: CodexBarMenuLayout.showUsageResetsTitle, action: #selector(toggleUsageResets), keyEquivalent: "")
        resetItem.target = self
        resetItem.state = showUsageResets ? .on : .off
        appearanceMenu.addItem(resetItem)

        appearanceMenu.addItem(.separator())
        addColorMenu(to: appearanceMenu)
        addAnimationMenu(to: appearanceMenu)

        let startAtLoginItem = NSMenuItem(title: CodexBarMenuLayout.startAtLoginTitle, action: #selector(toggleStartAtLogin), keyEquivalent: "")
        startAtLoginItem.target = self
        startAtLoginItem.state = startAtLoginMenuState()
        submenu.addItem(startAtLoginItem)

        item.submenu = submenu
        menu.addItem(item)
    }

    private func addColorMenu(to menu: NSMenu) {
        let item = NSMenuItem(title: CodexBarMenuLayout.colorTitle, action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        for mode in StatusIconColorMode.allCases {
            let modeItem = NSMenuItem(title: mode.title, action: #selector(setIconColorMode(_:)), keyEquivalent: "")
            modeItem.target = self
            modeItem.representedObject = mode.rawValue
            modeItem.state = iconColorMode == mode ? .on : .off
            submenu.addItem(modeItem)
        }

        item.submenu = submenu
        menu.addItem(item)
    }

    private func addAnimationMenu(to menu: NSMenu) {
        let item = NSMenuItem(title: CodexBarMenuLayout.animationTitle, action: nil, keyEquivalent: "")
        let submenu = NSMenu()

        for mode in StatusIconAnimationMode.allCases {
            let modeItem = NSMenuItem(title: mode.title, action: #selector(setIconAnimationMode(_:)), keyEquivalent: "")
            modeItem.target = self
            modeItem.representedObject = mode.rawValue
            modeItem.state = iconAnimationMode == mode ? .on : .off
            submenu.addItem(modeItem)
        }

        item.submenu = submenu
        menu.addItem(item)
    }

    private func addStatusRows(to menu: NSMenu) {
        menu.addItem(disabledItem(UsageFormatter.leftLine(snapshot.usage?.primary, fallbackLabel: "5h")))
        menu.addItem(disabledItem(UsageFormatter.leftLine(snapshot.usage?.secondary, fallbackLabel: "Week")))
        if showUsageResets {
            let now = Date()
            menu.addItem(disabledItem(UsageFormatter.resetLine(snapshot.usage?.primary, fallbackLabel: "5h", now: now)))
            menu.addItem(disabledItem(UsageFormatter.resetLine(snapshot.usage?.secondary, fallbackLabel: "Week", now: now)))
        }

        if let lastError = snapshot.lastError?.nilIfEmpty {
            menu.addItem(disabledItem(truncate("Data: \(lastError)", limit: 30)))
        }
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let title = truncate(title, limit: 30)
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func versionTitle() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown"
        return "Version \(version)"
    }

    private func startAtLoginMenuState() -> NSControl.StateValue {
        switch SMAppService.mainApp.status {
        case .enabled:
            return .on
        case .requiresApproval:
            return .mixed
        case .notRegistered, .notFound:
            return .off
        @unknown default:
            return .off
        }
    }

    @objc private func openCodex() {
        let workspace = NSWorkspace.shared
        if let appURL = workspace.urlForApplication(withBundleIdentifier: "com.openai.codex") {
            openCodexApplication(at: appURL)
            return
        }

        let fallbackURL = URL(fileURLWithPath: "/Applications/Codex.app")
        if FileManager.default.fileExists(atPath: fallbackURL.path) {
            openCodexApplication(at: fallbackURL)
        }
    }

    private func openCodexApplication(at appURL: URL) {
        NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func openCodexThread(_ session: CodexSession) {
        guard let threadURL = CodexBarPresentation.codexThreadURL(for: session.id),
              NSWorkspace.shared.open(threadURL)
        else {
            openCodex()
            return
        }
    }

    @objc private func toggleTimer() {
        showTimer.toggle()
        render()
    }

    @objc private func toggleProjectGrouping() {
        groupSessionsByProject.toggle()
    }

    @objc private func toggleRecentChats() {
        showRecentChats.toggle()
        refreshOpenSessionRows()
        loadSnapshot()
    }

    @objc private func toggleFiveHourUsage() {
        showFiveHourUsage.toggle()
        render()
    }

    @objc private func toggleWeeklyUsage() {
        showWeeklyUsage.toggle()
        render()
    }

    @objc private func toggleUsageResets() {
        showUsageResets.toggle()
    }

    @objc private func setIconColorMode(_ sender: NSMenuItem) {
        guard
            let rawValue = sender.representedObject as? String,
            let mode = StatusIconColorMode(rawValue: rawValue)
        else {
            return
        }

        iconColorMode = mode
        render()
    }

    @objc private func setIconAnimationMode(_ sender: NSMenuItem) {
        guard
            let rawValue = sender.representedObject as? String,
            let mode = StatusIconAnimationMode(rawValue: rawValue)
        else {
            return
        }

        iconAnimationMode = mode
        render()
        refreshOpenSessionRows()
    }

    @objc private func toggleStartAtLogin() {
        do {
            switch SMAppService.mainApp.status {
            case .enabled:
                try SMAppService.mainApp.unregister()
            case .notRegistered, .notFound:
                try SMAppService.mainApp.register()
            case .requiresApproval:
                showAlert(
                    message: "Approve Start at login in System Settings",
                    informativeText: "Open System Settings > General > Login Items & Extensions, then allow Codex Status Bar.",
                    buttons: ["OK"]
                )
            @unknown default:
                try SMAppService.mainApp.register()
            }
        } catch {
            showAlert(
                message: "Could not update Start at login",
                informativeText: error.localizedDescription,
                buttons: ["OK"]
            )
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func truncate(_ value: String, limit: Int) -> String {
        CodexBarPresentation.truncate(value, limit: limit)
    }

    private func singleLine(_ value: String) -> String {
        CodexBarPresentation.singleLine(value)
    }

}

private extension UserDefaults {
    func bool(forKey key: String, defaultValue: Bool) -> Bool {
        object(forKey: key) == nil ? defaultValue : bool(forKey: key)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private enum StatusDotPalette {
    static let approval = NSColor(calibratedRed: CGFloat(0x42) / 255, green: CGFloat(0xc6) / 255, blue: CGFloat(0x77) / 255, alpha: 1)
    static let unread = NSColor(calibratedRed: CGFloat(0x83) / 255, green: CGFloat(0xc4) / 255, blue: CGFloat(0xff) / 255, alpha: 1)

    static func color(for statusDot: CodexBarStatusDot) -> NSColor {
        switch statusDot {
        case .approval:
            return approval
        case .unread:
            return unread
        }
    }
}

private final class SessionMenuItemView: NSView {
    enum Style {
        case flat
        case grouped
        case recent

        var rowHeight: CGFloat { self == .recent ? 38 : 24 }
    }

    private enum LeadingIndicator: Equatable {
        case approval
        case active
        case staticActivity
        case unread
        case waitingForInput
        case disclosure
        case none
    }

    private static let iconBoxWidth: CGFloat = 10
    private static let indicatorTitleSpacing: CGFloat = 5

    private let width: CGFloat
    private let style: Style
    private var session: CodexSession
    private var animatesActivity: Bool
    private var renderedIndicator: LeadingIndicator?
    private var iconConstraints: [NSLayoutConstraint] = []
    private let iconBox = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let projectLabel = NSTextField(labelWithString: "")
    private let timeLabel = NSTextField(labelWithString: "")
    private let badgeView: BadgeView
    private let chevronView = NSImageView()
    private let clickHandler: (CodexSession) -> Void

    private var isOpenable: Bool {
        session.client == .app
    }

    private var trackingArea: NSTrackingArea?
    private var highlighted = false {
        didSet {
            updateColors()
            needsDisplay = true
        }
    }

    init(width: CGFloat, session: CodexSession, style: Style, now: Date, animatesActivity: Bool, clickHandler: @escaping (CodexSession) -> Void) {
        self.width = width
        self.style = style
        self.session = session
        self.animatesActivity = animatesActivity
        self.badgeView = BadgeView(text: session.client?.rawValue)
        self.clickHandler = clickHandler

        super.init(frame: NSRect(origin: .zero, size: NSSize(width: width, height: style.rowHeight)))

        setupLayout()
        update(session: session, now: now, animatesActivity: animatesActivity)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: width, height: style.rowHeight)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(NSSize(width: min(newSize.width, width), height: style.rowHeight))
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        guard highlighted else { return }

        NSColor.controlAccentColor.setFill()
        let rect = bounds.insetBy(dx: 5, dy: 1)
        NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()

        if let trackingArea {
            removeTrackingArea(trackingArea)
        }

        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        guard isOpenable else { return }
        highlighted = true
    }

    override func mouseExited(with event: NSEvent) {
        highlighted = false
    }

    override func mouseDown(with event: NSEvent) {
        guard isOpenable else { return }
        clickHandler(session)
    }

    func update(session: CodexSession, now: Date, animatesActivity: Bool) {
        if self.session == session, self.animatesActivity == animatesActivity, renderedIndicator != nil {
            updateElapsedTime(now: now)
            return
        }
        self.session = session
        self.animatesActivity = animatesActivity
        if !isOpenable {
            highlighted = false
        }
        toolTip = session.statusLabel

        let title = style == .flat ? session.title : CodexBarPresentation.chatTitle(for: session)
        if titleLabel.stringValue != title {
            titleLabel.stringValue = title
        }
        if style == .recent {
            let project = CodexBarPresentation.projectName(for: session)
            projectLabel.stringValue = project
            toolTip = [title, project, session.lastCompletedAt?.formatted(date: .abbreviated, time: .shortened)]
                .compactMap { $0 }.joined(separator: "\n")
        }
        badgeView.update(text: session.client?.rawValue)
        updateIconIfNeeded(indicator: leadingIndicator(for: session))
        updateElapsedTime(now: now)
        updateColors()
    }

    private func setupLayout() {
        iconBox.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .menuFont(ofSize: 13)
        configureSingleLineLabel(titleLabel, lineBreakMode: .byTruncatingTail)
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        timeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        configureSingleLineLabel(timeLabel, lineBreakMode: .byTruncatingTail)
        timeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        timeLabel.setContentHuggingPriority(.required, for: .horizontal)

        badgeView.setContentCompressionResistancePriority(.required, for: .horizontal)
        badgeView.setContentHuggingPriority(.required, for: .horizontal)

        let textView: NSView
        if style == .recent {
            projectLabel.font = .menuFont(ofSize: 11)
            configureSingleLineLabel(projectLabel, lineBreakMode: .byTruncatingTail)
            projectLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            let labels = NSStackView(views: [titleLabel, projectLabel])
            labels.orientation = .vertical
            labels.alignment = .leading
            labels.spacing = 2
            labels.setContentHuggingPriority(.defaultLow, for: .horizontal)
            labels.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            textView = labels
        } else {
            textView = titleLabel
        }

        let stack = NSStackView(views: [iconBox, textView, timeLabel, badgeView])
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.detachesHiddenViews = true
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.distribution = .fill
        stack.setCustomSpacing(Self.indicatorTitleSpacing, after: iconBox)
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconBox.widthAnchor.constraint(equalToConstant: Self.iconBoxWidth),
            iconBox.heightAnchor.constraint(equalToConstant: 14),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: style == .grouped ? 26 : 12),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    private func updateIconIfNeeded(indicator: LeadingIndicator) {
        guard renderedIndicator != indicator else { return }

        NSLayoutConstraint.deactivate(iconConstraints)
        iconConstraints.removeAll()
        iconBox.subviews.forEach { $0.removeFromSuperview() }
        renderedIndicator = indicator

        switch indicator {
        case .approval:
            let dotView = StatusDotView(color: StatusDotPalette.approval)
            dotView.translatesAutoresizingMaskIntoConstraints = false
            iconBox.addSubview(dotView)

            iconConstraints = [
                dotView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
                dotView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
                dotView.widthAnchor.constraint(equalToConstant: 7),
                dotView.heightAnchor.constraint(equalToConstant: 7),
            ]

        case .active:
            let spinner = NSProgressIndicator()
            spinner.translatesAutoresizingMaskIntoConstraints = false
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.isIndeterminate = true
            spinner.isDisplayedWhenStopped = true
            spinner.startAnimation(nil)
            iconBox.addSubview(spinner)

            iconConstraints = [
                spinner.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
                spinner.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
                spinner.widthAnchor.constraint(equalToConstant: 12),
                spinner.heightAnchor.constraint(equalToConstant: 12),
            ]

        case .unread, .waitingForInput, .staticActivity:
            let dotView = StatusDotView(color: indicator == .unread ? StatusDotPalette.unread : .secondaryLabelColor)
            dotView.translatesAutoresizingMaskIntoConstraints = false
            iconBox.addSubview(dotView)

            iconConstraints = [
                dotView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
                dotView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
                dotView.widthAnchor.constraint(equalToConstant: 7),
                dotView.heightAnchor.constraint(equalToConstant: 7),
            ]

        case .disclosure:
            chevronView.translatesAutoresizingMaskIntoConstraints = false
            chevronView.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
            chevronView.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
            iconBox.addSubview(chevronView)

            iconConstraints = [
                chevronView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
                chevronView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
                chevronView.widthAnchor.constraint(equalToConstant: 8),
                chevronView.heightAnchor.constraint(equalToConstant: 10),
            ]
        case .none:
            break
        }

        NSLayoutConstraint.activate(iconConstraints)
    }

    private func leadingIndicator(for session: CodexSession) -> LeadingIndicator {
        if session.isUnread {
            return .unread
        }

        if let statusLabel = session.statusLabel,
           CodexBarPresentation.isApprovalLabel(statusLabel) {
            return .approval
        }

        if session.isWaitingForInput {
            return .waitingForInput
        }

        if session.isActive {
            return animatesActivity ? .active : .staticActivity
        }

        return isOpenable ? .disclosure : .none
    }

    private func updateColors() {
        let primaryColor: NSColor
        let secondaryColor: NSColor

        if highlighted {
            primaryColor = .selectedMenuItemTextColor
            secondaryColor = .selectedMenuItemTextColor.withAlphaComponent(0.84)
        } else if style == .recent || session.isVisibleInSessionMenu {
            primaryColor = .labelColor
            secondaryColor = .secondaryLabelColor
        } else {
            primaryColor = .secondaryLabelColor
            secondaryColor = .tertiaryLabelColor
        }

        titleLabel.textColor = primaryColor
        projectLabel.textColor = secondaryColor
        timeLabel.textColor = secondaryColor
        chevronView.contentTintColor = secondaryColor
        badgeView.rowHighlighted = highlighted
    }

    private func updateElapsedTime(now: Date) {
        let timeText: String
        if style == .recent, let completedAt = session.lastCompletedAt {
            timeText = Calendar.current.isDate(completedAt, inSameDayAs: now)
                ? completedAt.formatted(date: .omitted, time: .shortened)
                : completedAt.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        } else if session.isWaitingForInput {
            timeText = "Waiting for input"
        } else {
            timeText = session.activeStartedAt.map { Self.elapsedText(since: $0, now: now) } ?? ""
        }
        guard timeLabel.stringValue != timeText || timeLabel.isHidden != timeText.isEmpty else { return }

        timeLabel.stringValue = timeText
        timeLabel.isHidden = timeText.isEmpty
        timeLabel.invalidateIntrinsicContentSize()
        needsLayout = true
    }

    private static func elapsedText(since start: Date, now: Date) -> String {
        CodexBarPresentation.elapsedText(since: start, now: now)
    }

    private func configureSingleLineLabel(_ label: NSTextField, lineBreakMode: NSLineBreakMode) {
        label.lineBreakMode = lineBreakMode
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.cell?.wraps = false
        label.cell?.isScrollable = false
        label.cell?.lineBreakMode = lineBreakMode
    }
}

private final class StatusDotView: NSView {
    private var color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    func update(color: NSColor) {
        guard !self.color.isEqual(color) else { return }

        self.color = color
        needsDisplay = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: 7, height: 7)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(ovalIn: bounds).fill()
    }
}

private final class BadgeView: NSButton {
    private var text: String?
    private let badgeFont = NSFont.systemFont(ofSize: 10, weight: .semibold)

    var rowHighlighted = false {
        didSet {
            updateTitleColor()
        }
    }

    init(text: String?) {
        self.text = nil
        super.init(frame: .zero)
        setupLayout()
        update(text: text)
    }

    func update(text: String?) {
        guard self.text != text else { return }

        self.text = text
        isHidden = text == nil
        title = text ?? ""
        updateTitleColor()
        invalidateIntrinsicContentSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        guard text != nil else { return .zero }

        let size = super.intrinsicContentSize
        return NSSize(width: max(30, ceil(size.width)), height: ceil(size.height))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func setupLayout() {
        bezelStyle = .badge
        controlSize = .small
        font = badgeFont
        imagePosition = .noImage
        alignment = .center
        isBordered = true
        isTransparent = false
        focusRingType = .none
        refusesFirstResponder = true
        setButtonType(.momentaryChange)
    }

    private func updateTitleColor() {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: badgeFont,
            .foregroundColor: rowHighlighted ? NSColor.selectedMenuItemTextColor : NSColor.secondaryLabelColor,
        ]
        attributedTitle = NSAttributedString(string: title, attributes: attributes)
    }
}
