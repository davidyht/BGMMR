import Cocoa

let kHearthstoneBundleID = "unity.Blizzard Entertainment.Hearthstone"

/// Spawns the bundled bgmmr-reader against a Hearthstone pid and parses its JSON stream.
final class LeaderboardReader {
    static let shared = LeaderboardReader()
    private let lock = NSLock()
    private var process: Process?
    private var buffer = Data()
    private var pid: pid_t = 0
    private var heard = false           // the script in the game answered at least once
    private var broken = false          // it answered that it cannot find the player list
    private init() {}

    private var helperURL: URL? {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/bgmmr-reader")
    }

    var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return process != nil }
    var hasAnswered: Bool { lock.lock(); defer { lock.unlock() }; return heard }
    var cannotRead: Bool { lock.lock(); defer { lock.unlock() }; return broken }
    var attachedPid: pid_t { lock.lock(); defer { lock.unlock() }; return pid }

    func start(pid newPid: pid_t) {
        stop()
        guard let helper = helperURL, FileManager.default.isExecutableFile(atPath: helper.path) else {
            NSLog("BGMMR: helper not found at \(helperURL?.path ?? "nil")"); return
        }
        let proc = Process()
        proc.executableURL = helper
        proc.arguments = ["\(newPid)"]
        let out = Pipe()
        proc.standardOutput = out
        proc.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] h in self?.consume(h.availableData) }
        // If the helper exits (HS quit, attach failed, crash), clean up so the watcher retries.
        proc.terminationHandler = { [weak self] p in
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.lock.lock()
                if self.process === p { self.process = nil; self.pid = 0; self.buffer.removeAll(); self.heard = false; self.broken = false }
                self.lock.unlock()
                MmrModel.shared.reset()
            }
        }
        do {
            try proc.run()
            lock.lock(); process = proc; pid = newPid; lock.unlock()
            NSLog("BGMMR: reader attached to pid \(newPid)")
        } catch { NSLog("BGMMR: reader failed: \(error)") }
    }

    func stop() {
        lock.lock(); let p = process; process = nil; pid = 0; buffer.removeAll(); heard = false; broken = false; lock.unlock()
        if let p = p {
            (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            p.terminationHandler = nil
            p.terminate()
        }
    }

    private func consume(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        let nl = UInt8(ascii: "\n")
        while let i = buffer.firstIndex(of: nl) {
            let line = buffer.subdata(in: buffer.startIndex..<i)
            buffer.removeSubrange(buffer.startIndex...i)
            handle(line)
        }
    }

    private func handle(_ line: Data) {
        guard !line.isEmpty,
              let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let payload = obj["payload"] as? [String: Any] else { return }
        if let players = payload["players"] as? [[String: Any]] {
            let mode = payload["mode"] as? String ?? "unknown"
            lock.lock(); heard = true; broken = payload["problem"] is String; lock.unlock()
            // Forward every state, including empty ones: an empty set means no opponents
            // are visible (menu / between games) and lets the model clear the old list.
            MmrModel.shared.setState(players: players.compactMap(LobbyPlayer.init), mode: mode, me: payload["me"] as? String,
                                     myRatings: payload["ratings"] as? [String: Int] ?? [:])
        }
    }
}

/// Polls for Hearthstone and keeps the reader attached. Exposes a status for the menu.
final class HearthstoneWatcher {
    static let shared = HearthstoneWatcher()
    enum State { case disabled, noGame, rosetta, connecting, connected, unreadable }
    private(set) var state: State = .noGame {
        didSet { if state != oldValue { onStateChange?(state) } }
    }
    var onStateChange: ((State) -> Void)?
    private var timer: Timer?
    private init() {}

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.tick() }
        tick()
    }

    /// Re-evaluate immediately (e.g. after toggling Enabled).
    func refresh() { tick() }

    private var sawHearthstone = false
    private var noGameTicks = 0
    private var connectingSince: Date?      // nil once the script in the game answers
    private var regionPid: pid_t = 0        // the game process whose region we know
    /// The game needs some seconds before it can be read, so give it time before we complain.
    private static let connectTimeout: TimeInterval = 60

    private func hearthstone() -> NSRunningApplication? {
        let apps = NSWorkspace.shared.runningApplications
        if !Settings.hearthstonePath.isEmpty {
            let target = URL(fileURLWithPath: Settings.hearthstonePath).standardizedFileURL
            if let a = apps.first(where: { $0.bundleURL?.standardizedFileURL == target }) { return a }
        }
        return apps.first { $0.bundleIdentifier == kHearthstoneBundleID }
    }

    private func tick() {
        if !Settings.enabled {
            if LeaderboardReader.shared.isRunning { LeaderboardReader.shared.stop(); MmrModel.shared.reset() }
            state = .disabled; return
        }
        guard let app = hearthstone(), !app.isTerminated else {
            if LeaderboardReader.shared.isRunning { LeaderboardReader.shared.stop(); MmrModel.shared.reset() }
            connectingSince = nil
            state = .noGame
            // Auto-quit once Hearthstone has been seen and then closed (auto-start mode only).
            // Require a *sustained* absence plus an independent confirmation that HS is
            // really gone, so a transient runningApplications blip (common under the heavy
            // load at end-of-game) can't close the app while you're still playing.
            // Gate on the launchd agent actually being installed (same source of truth as
            // the menu), not a separate UserDefaults flag that can drift out of sync.
            if AutoStart.isInstalled && sawHearthstone {
                noGameTicks += 1
                let confirmedGone = NSRunningApplication
                    .runningApplications(withBundleIdentifier: kHearthstoneBundleID)
                    .allSatisfy { $0.isTerminated }
                if noGameTicks >= 6 && confirmedGone { NSApp.terminate(nil) }
            }
            return
        }
        sawHearthstone = true
        noGameTicks = 0
        // Frida can't inject into a Rosetta/translated process — needs native arm64.
        if app.executableArchitecture != NSBundleExecutableArchitectureARM64 {
            if LeaderboardReader.shared.isRunning { LeaderboardReader.shared.stop(); MmrModel.shared.reset() }
            state = .rosetta; return
        }
        let pid = app.processIdentifier
        detectRegion(pid: pid, launched: app.launchDate)
        let reader = LeaderboardReader.shared
        if !(reader.isRunning && reader.attachedPid == pid) {
            MmrModel.shared.reset()
            reader.start(pid: pid)
        }
        if reader.hasAnswered {
            connectingSince = nil
            state = reader.cannotRead ? .unreadable : .connected
        } else {
            let since = connectingSince ?? Date()
            connectingSince = since
            state = Date().timeIntervalSince(since) > HearthstoneWatcher.connectTimeout ? .unreadable : .connecting
        }
    }

    /// The game writes its region to the log a few seconds after it starts.
    private func detectRegion(pid: pid_t, launched: Date?) {
        guard Settings.regionAuto, regionPid != pid, let region = GameLog.region(since: launched) else { return }
        regionPid = pid
        if Settings.region != region { Settings.region = region }
    }
}
