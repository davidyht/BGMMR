import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!

    func applicationDidFinishLaunching(_ note: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "MMR"
        statusItem.button?.toolTip = "Battlegrounds Opponent MMR"
        let menu = NSMenu()
        menu.delegate = self                // rebuilt each time it opens, so status is live
        statusItem.menu = menu

        if !Settings.firstRunDone {
            if !runFirstRun() { NSApp.terminate(nil); return }
            Settings.firstRunDone = true
        }
        HearthstoneWatcher.shared.onStateChange = { [weak self] state in
            self?.updateTitle()
            MmrPanel.shared.setNotice(AppDelegate.notice(for: state))
            if state == .unreadable { Updater.shared.check { _ in } }     // a fix may be out already
        }
        HearthstoneWatcher.shared.start()
        Updater.shared.onChange = { [weak self] in self?.updateTitle() }
        Updater.shared.start()
        if #available(macOS 13.0, *) {
            MatchRecorder.shared.onProblem = { [weak self] in self?.updateTitle() }
            MatchRecorder.shared.refresh()
            if Settings.recordMatch { ScreenPermission.askAtLaunch() }
        }
        updateTitle()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard #available(macOS 13.0, *), Settings.recordMatch else { return .terminateNow }
        MatchRecorder.shared.finish { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    /// Recording is on, but the last match was not recorded or the next one will not be.
    private var cannotRecord: Bool {
        guard #available(macOS 13.0, *), Settings.recordMatch else { return false }
        return !ScreenPermission.allowed || MatchRecorder.shared.problem != nil
    }

    private func updateTitle() {
        let state = HearthstoneWatcher.shared.state
        let mark = AppDelegate.notice(for: state) != nil || cannotRecord ? " ⚠" : Updater.shared.available != nil ? " ↑" : ""
        statusItem.button?.title = "MMR" + mark
    }

    /// What the player must know, because no ratings will appear.
    private static func notice(for state: HearthstoneWatcher.State) -> String? {
        switch state {
        case .unreadable: return "Cannot read this Hearthstone version. Look for an update in the MMR menu."
        case .rosetta: return "Hearthstone runs under Rosetta. BGMMR needs the Apple Silicon version."
        default: return nil
        }
    }

    /// First-launch: disclaimer + region pick. Returns false if the user declines.
    private func runFirstRun() -> Bool {
        NSApp.activate(ignoringOtherApps: true)

        let disc = NSAlert()
        disc.messageText = "Before you start"
        disc.informativeText = """
        BGMMR shows your opponents' Battlegrounds MMR by reading Hearthstone's memory (via code \
        injection). This is a gray area under Blizzard's Terms of Service and carries a real risk \
        of anti-cheat action on your account. It is not affiliated with or endorsed by Blizzard.

        Use at your own risk.
        """
        disc.alertStyle = .warning
        disc.addButton(withTitle: "I Understand — Continue")
        disc.addButton(withTitle: "Quit")
        if disc.runModal() != .alertFirstButtonReturn { return false }

        let detected = GameLog.region()
        let pick = NSAlert()
        pick.messageText = "Set up BGMMR"
        pick.informativeText = "BGMMR looks up ratings on the leaderboard of your region. You can change both choices later in the MMR menu."
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 30, width: 280, height: 26))
        popup.addItems(withTitles: ["Region: automatic" + (detected.map { " (\($0.short))" } ?? "")] + Region.allCases.map { $0.label })
        let autoStart = NSButton(checkboxWithTitle: "Start and quit together with Hearthstone", target: nil, action: nil)
        autoStart.frame = NSRect(x: 2, y: 0, width: 278, height: 22)
        autoStart.state = .on
        let choices = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 58))
        choices.addSubview(popup)
        choices.addSubview(autoStart)
        pick.accessoryView = choices
        pick.addButton(withTitle: "Save")
        pick.runModal()
        Settings.regionAuto = popup.indexOfSelectedItem <= 0
        if Settings.regionAuto {
            if let detected { Settings.region = detected }
        } else {
            Settings.region = Region.allCases[popup.indexOfSelectedItem - 1]
        }
        if autoStart.state == .on, let note = AutoStart.install() { showInfo(note) }
        return true
    }

    // Rebuild on open so the status line + checkmarks are current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "Battlegrounds Opponent MMR", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        let status = NSMenuItem(title: statusLine(), action: nil, keyEquivalent: "")
        status.isEnabled = false
        menu.addItem(status)
        if let end = RankService.shared.blockedUntil(Settings.region) {
            let time = DateFormatter.localizedString(from: end, dateStyle: .none, timeStyle: .short)
            menu.addItem(NSMenuItem(title: "Ratings: the server refuses requests, next try after \(time)", action: nil, keyEquivalent: ""))
        }
        menu.addItem(.separator())

        addItem(menu, "Enabled", #selector(toggleEnabled), state: Settings.enabled)

        let regionMenu = NSMenu()
        addItem(regionMenu, "Automatic" + (Settings.regionAuto ? " (\(Settings.region.short))" : ""),
                #selector(setRegionAuto), state: Settings.regionAuto)
        regionMenu.addItem(.separator())
        for r in Region.allCases {
            let it = NSMenuItem(title: r.label, action: #selector(setRegion(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = r.rawValue
            it.state = (!Settings.regionAuto && Settings.region == r) ? .on : .off
            regionMenu.addItem(it)
        }
        let regionItem = NSMenuItem(title: "Region", action: nil, keyEquivalent: "")
        regionItem.submenu = regionMenu
        menu.addItem(regionItem)

        addItem(menu, "Show yourself in the list", #selector(toggleShowSelf), state: Settings.showSelf)
        let hsTitle = Settings.hearthstonePath.isEmpty
            ? "Set Hearthstone path… (auto-detect)"
            : "Hearthstone: \((Settings.hearthstonePath as NSString).lastPathComponent) — change…"
        addItem(menu, hsTitle, #selector(setHearthstonePath))
        if !Settings.hearthstonePath.isEmpty {
            addItem(menu, "Use auto-detect (clear path)", #selector(clearHearthstonePath))
        }
        addItem(menu, "Show panel preview", #selector(showPreview))
        addItem(menu, "Zoom In", #selector(zoomIn), key: "+")
        addItem(menu, "Zoom Out", #selector(zoomOut), key: "-")

        if #available(macOS 13.0, *) {
            menu.addItem(.separator())
            addItem(menu, "Record the last match as video" + (MatchRecorder.shared.isRecording ? " (recording)" : ""),
                    #selector(toggleRecording), state: Settings.recordMatch)
            if Settings.recordMatch, !ScreenPermission.allowed {
                addItem(menu, "⚠ Allow screen recording for BGMMR…", #selector(allowRecording))
            }
            if let problem = MatchRecorder.shared.problem {
                menu.addItem(NSMenuItem(title: "⚠ Not recorded: \(problem)", action: nil, keyEquivalent: ""))
            }
            if FileManager.default.fileExists(atPath: MatchRecorder.page.path) {
                addItem(menu, "Watch the last match", #selector(watchLastMatch))
            }
        }

        menu.addItem(.separator())
        addItem(menu, "Auto-start with Hearthstone", #selector(toggleAutoStart), state: AutoStart.isInstalled)
        addItem(menu, "Update ratings hourly in background", #selector(toggleBackgroundUpdate), state: BackgroundUpdate.isInstalled)

        menu.addItem(.separator())
        if Updater.shared.installing {
            menu.addItem(NSMenuItem(title: "Downloading update…", action: nil, keyEquivalent: ""))
        } else if let update = Updater.shared.available {
            addItem(menu, "Update to \(update.version) (restarts BGMMR)", #selector(installUpdate))
        } else {
            addItem(menu, "Check for updates (this is \(Updater.currentVersion))", #selector(checkForUpdates))
        }
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @discardableResult
    private func addItem(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "", state: Bool? = nil) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: action, keyEquivalent: key)
        it.target = self
        if let s = state { it.state = s ? .on : .off }
        menu.addItem(it)
        return it
    }

    private func statusLine() -> String {
        switch HearthstoneWatcher.shared.state {
        case .disabled:   return "Disabled"
        case .noGame:     return "Hearthstone: not running"
        case .rosetta:    return "Hearthstone: under Rosetta — switch to Apple Silicon"
        case .connecting: return "Hearthstone: connecting…"
        case .connected:  return "Hearthstone: connected"
        case .unreadable: return "Cannot read this Hearthstone version. Look for an update below."
        }
    }

    // MARK: actions

    @objc private func toggleEnabled() {
        Settings.enabled.toggle()
        HearthstoneWatcher.shared.refresh()
    }

    @objc private func setRegion(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let r = Region(rawValue: raw) {
            Settings.regionAuto = false
            Settings.region = r
        }
    }

    @objc private func setRegionAuto() {
        Settings.regionAuto = true
        if let r = GameLog.region() { Settings.region = r }
    }

    @objc private func showPreview() { MmrPanel.shared.showPreview() }
    @objc private func zoomIn() { MmrPanel.shared.zoom(by: 0.15) }
    @objc private func zoomOut() { MmrPanel.shared.zoom(by: -0.15) }

    @objc private func toggleShowSelf() {
        Settings.showSelf.toggle()
        MmrModel.shared.publish()
    }

    @objc private func toggleRecording() {
        guard #available(macOS 13.0, *) else { return }
        defer { updateTitle() }
        Settings.recordMatch.toggle()
        MatchRecorder.shared.refresh()
        guard Settings.recordMatch else { return }
        if !GameLogSetup.missing.isEmpty, !setUpGameLog() {
            Settings.recordMatch = false
            MatchRecorder.shared.refresh()
            return
        }
        if !ScreenPermission.allowed { ScreenPermission.request() }
    }

    /// Returns false if the game log stays off.
    private func setUpGameLog() -> Bool {
        let a = NSAlert()
        a.messageText = "Turn on Hearthstone's game log?"
        a.informativeText = """
        BGMMR needs this log to see when a match and each turn starts. HSTracker uses the same log. \
        BGMMR adds the missing lines to:

        \(GameLogSetup.missing.map { $0.path }.joined(separator: "\n"))

        It takes effect the next time Hearthstone starts.
        """
        a.addButton(withTitle: "Turn On")
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return false }
        if let error = GameLogSetup.apply() { showInfo(error); return false }
        return true
    }

    @objc private func allowRecording() { ScreenPermission.request() }

    @objc private func watchLastMatch() {
        if #available(macOS 13.0, *) { NSWorkspace.shared.open(MatchRecorder.page) }
    }

    @objc private func toggleAutoStart() {
        if AutoStart.isInstalled {
            AutoStart.remove()
        } else if let note = AutoStart.install() {
            showInfo(note)
        }
    }

    @objc private func toggleBackgroundUpdate() {
        if BackgroundUpdate.isInstalled {
            BackgroundUpdate.remove()
        } else if let error = BackgroundUpdate.install() {
            showInfo(error)
        }
    }

    @objc private func checkForUpdates() {
        Updater.shared.check { [weak self] ok in
            if !ok {
                self?.showInfo("Could not reach GitHub. Try again later.")
            } else if let update = Updater.shared.available {
                self?.showInfo("BGMMR \(update.version) is available. Choose “Update to \(update.version)” in the MMR menu to install it.")
            } else {
                self?.showInfo("BGMMR \(Updater.currentVersion) is the latest version.")
            }
        }
    }

    @objc private func installUpdate() {
        Updater.shared.install { [weak self] reason in
            self?.showInfo("The update failed: \(reason)\n\nYou can download it by hand from the page that opens next.")
            NSWorkspace.shared.open(Updater.releasesPage)
        }
    }

    @objc private func setHearthstonePath() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedFileTypes = ["app"]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Choose"
        panel.message = "Select Hearthstone.app (only needed if auto-detect fails)."
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            Settings.hearthstonePath = url.path
            AutoStart.refreshIfInstalled()
            HearthstoneWatcher.shared.refresh()
        }
    }

    @objc private func clearHearthstonePath() {
        Settings.hearthstonePath = ""
        AutoStart.refreshIfInstalled()
        HearthstoneWatcher.shared.refresh()
    }

    private func showInfo(_ text: String) {
        let a = NSAlert(); a.messageText = "BGMMR"; a.informativeText = text
        a.addButton(withTitle: "OK")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}
