import Foundation

/// Installs a launchd agent that starts BGMMR when Hearthstone becomes active (it watches
/// Hearthstone's log folder, which the game writes to on launch). The app quits itself when
/// Hearthstone closes, so the app itself does not run while you're not playing.
enum AutoStart {
    static let label = "net.bgmmr.opponentmmr.autostart"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Hearthstone's log directory (sibling of Hearthstone.app), derived from the manual path
    /// if set, else the default install location.
    static func logsDir() -> String {
        if !Settings.hearthstonePath.isEmpty {
            return URL(fileURLWithPath: Settings.hearthstonePath)
                .deletingLastPathComponent().appendingPathComponent("Logs").path
        }
        return "/Applications/Hearthstone/Logs"
    }

    @discardableResult
    static func install() -> String? {
        let appPath = Bundle.main.bundlePath
        let logs = logsDir()
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/usr/bin/open", "-g", appPath],
            "WatchPaths": [logs],
            "RunAtLoad": false,
        ]
        do {
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plistURL)
            _ = launchctl(["unload", plistURL.path])      // reload if it was loaded
            _ = launchctl(["load", "-w", plistURL.path])
            Settings.autoStart = true
            if !FileManager.default.fileExists(atPath: logs) {
                return "Enabled, but \(logs) doesn't exist yet — it will start working after Hearthstone has run once (or set the Hearthstone path)."
            }
            return nil
        } catch {
            return "Failed to enable auto-start: \(error.localizedDescription)"
        }
    }

    static func remove() {
        _ = launchctl(["unload", "-w", plistURL.path])
        try? FileManager.default.removeItem(at: plistURL)
        Settings.autoStart = false
    }

    /// Re-install if the watched path changed (e.g. user set a new Hearthstone path).
    static func refreshIfInstalled() {
        if isInstalled { _ = install() }
    }

    @discardableResult
    fileprivate static func launchctl(_ args: [String]) -> Int32 {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus } catch { return -1 }
    }
}

/// Installs a launchd agent that records the leaderboard once an hour, also while BGMMR and
/// Hearthstone are closed, so rating history does not depend on when you play. Each run
/// starts this app's binary with `--update-history`: no UI, and it exits after the load.
enum BackgroundUpdate {
    static let label = "net.bgmmr.opponentmmr.history"
    private static let interval = 3600

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistURL.path) }

    /// Returns an error message, or nil if it worked.
    static func install() -> String? {
        let dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": [Bundle.main.executablePath ?? "", "--update-history"],
            "StartInterval": interval,
            "RunAtLoad": true,
            "ProcessType": "Background",
        ]
        do {
            try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: plistURL)
        } catch {
            return "Failed to enable background updates: \(error.localizedDescription)"
        }
        AutoStart.launchctl(["unload", plistURL.path])
        AutoStart.launchctl(["load", "-w", plistURL.path])
        return nil
    }

    static func remove() {
        AutoStart.launchctl(["unload", "-w", plistURL.path])
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// The `--update-history` run: loads solo and duos for the chosen region, then exits.
    /// Tries again after a minute if a load fails, because the network is often not ready
    /// right after the Mac wakes up.
    static func run() -> Never {
        update(attemptsLeft: 3)
        dispatchMain()
    }

    private static func update(attemptsLeft: Int) {
        let region = Settings.region
        let group = DispatchGroup()
        let missing = [false, true].filter { !RankService.shared.isLoaded(region: region, duos: $0) }
        for duos in missing {
            group.enter()
            RankService.shared.prefetch(region: region, duos: duos) { group.leave() }
        }
        group.notify(queue: .main) {
            let ok = [false, true].allSatisfy { RankService.shared.isLoaded(region: region, duos: $0) }
            if ok { exit(0) }
            NSLog("BGMMR: background update failed, \(attemptsLeft - 1) attempts left")
            if attemptsLeft <= 1 || RankService.shared.isBlocked(region) { exit(1) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 65) { update(attemptsLeft: attemptsLeft - 1) }
        }
    }
}
