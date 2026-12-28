import AVFoundation
import Cocoa
import ScreenCaptureKit

/// Follows Hearthstone's Power.log to learn when a Battlegrounds match starts and ends, and
/// when each turn and each Timewarped Tavern (时空扭曲) begins.
struct MatchLog {
    struct Checkpoint { var turn: Int; var warp: Int?; var clock: Double }     // clock: seconds after midnight

    private(set) var inMatch = false
    private(set) var match = 0                      // counts the matches seen in the log
    private(set) var checkpoints = [Checkpoint]()   // of the latest match
    private(set) var began: Double?                 // clock time of the latest match

    private var path = ""
    private var file: FileHandle?
    private var offset: UInt64 = 0
    private var rest = Data()                       // an unfinished line

    private enum Mark: CaseIterable {
        case begin, end, turn, warp
        // The game writes PowerTaskList lines when the event is on the screen. The GameState
        // copy comes earlier, before the fight animation.
        static let shown = "PowerTaskList.DebugPrintPower() -     TAG_CHANGE Entity=GameEntity tag="
        var pattern: Data {
            switch self {
            case .begin: return Data(" GameState.DebugPrintGame() - GameType=GT_BATTLEGROUNDS".utf8)
            case .end:   return Data((Mark.shown + "STATE value=COMPLETE").utf8)
            case .turn:  return Data((Mark.shown + "TURN value=").utf8)
            case .warp:  return Data((Mark.shown + "BACON_ALT_TAVERN_IN_PROGRESS value=1").utf8)
            }
        }
    }
    private static let patterns = Mark.allCases.map { ($0, $0.pattern) }

    /// Reads what the game wrote since the last call.
    mutating func read(logsDir: String = AutoStart.logsDir()) {
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: logsDir)) ?? []
        guard let newest = folders.filter({ $0.hasPrefix("Hearthstone_") }).max() else { return }
        let current = logsDir + "/" + newest + "/Power.log"
        if current != path { path = current; file = nil; restart() }
        if file == nil { file = FileHandle(forReadingAtPath: path) }
        guard let file, let size = try? file.seekToEnd() else { return }
        if size < offset { restart() }              // the game empties its logs when it closes
        guard size > offset, (try? file.seek(toOffset: offset)) != nil else { return }
        while autoreleasepool(invoking: {
            guard let new = try? file.read(upToCount: 4 << 20), !new.isEmpty else { return false }
            offset += UInt64(new.count)
            let block = rest + new
            guard let last = block.lastIndex(of: UInt8(ascii: "\n")) else { rest = block; return true }
            scan(block.subdata(in: 0..<last + 1))
            rest = block.subdata(in: last + 1..<block.count)
            return true
        }) {}
    }

    private mutating func restart() { inMatch = false; offset = 0; rest = Data() }

    private mutating func scan(_ block: Data) {
        var hits = [(at: Range<Int>, mark: Mark)]()
        for (mark, pattern) in MatchLog.patterns {
            var from = 0
            while let r = block.range(of: pattern, in: from..<block.count) { hits.append((r, mark)); from = r.upperBound }
        }
        for hit in hits.sorted(by: { $0.at.lowerBound < $1.at.lowerBound }) {
            switch hit.mark {
            case .begin:
                inMatch = true; match += 1; checkpoints = []
                began = MatchLog.clock(before: hit.at.lowerBound, in: block)
            case .end: inMatch = false
            case .turn:
                let digits = block[hit.at.upperBound...].prefix { $0 >= 48 && $0 <= 57 }
                // The game counts the shop and the fight as separate turns. Odd ones are shops.
                guard let n = Int(String(decoding: digits, as: UTF8.self)), n % 2 == 1,
                      let clock = MatchLog.clock(before: hit.at.lowerBound, in: block) else { continue }
                let turn = (n + 1) / 2
                if checkpoints.last?.turn != turn { checkpoints.append(Checkpoint(turn: turn, warp: nil, clock: clock)) }
            case .warp:
                guard let i = checkpoints.indices.last, checkpoints[i].warp == nil,
                      let clock = MatchLog.clock(before: hit.at.lowerBound, in: block) else { continue }
                checkpoints[i].warp = checkpoints.filter { $0.warp != nil }.count + 1
                checkpoints[i].clock = clock
            }
        }
    }

    /// The time at the start of a line, e.g. "D 16:23:12.0098850 PowerTaskList…".
    private static func clock(before index: Int, in block: Data) -> Double? {
        let start = (block[..<index].lastIndex(of: UInt8(ascii: "\n")) ?? -1) + 1
        let words = String(decoding: block[start..<index], as: UTF8.self).split(separator: " ")
        guard words.count >= 2 else { return nil }
        let t = words[1].split(separator: ":").compactMap { Double($0) }
        return t.count == 3 ? t[0] * 3600 + t[1] * 60 + t[2] : nil
    }
}

/// The two settings that make Hearthstone write its Power.log. HSTracker and other trackers use
/// the same ones, so on many Macs they are there already.
enum GameLogSetup {
    private static var files: [(url: URL, section: String, keys: [(String, String)])] {
        [(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/Blizzard/Hearthstone/log.config"),
          "Power", [("LogLevel", "1"), ("FilePrinting", "true"), ("Verbose", "true")]),
         // Without this, the game stops writing the log in the middle of a match.
         (URL(fileURLWithPath: AutoStart.logsDir()).deletingLastPathComponent().appendingPathComponent("client.config"),
          "Log", [("FileSizeLimit.Int", "-1")])]
    }

    /// The files that need a change.
    static var missing: [URL] {
        files.filter { f in
            let text = (try? String(contentsOf: f.url, encoding: .utf8)) ?? ""
            return adding(f.keys, to: f.section, in: text) != text
        }.map { $0.url }
    }

    /// Adds only what is missing. Returns an error message, or nil if it worked.
    static func apply() -> String? {
        for f in files {
            do {
                var text = ""
                if FileManager.default.fileExists(atPath: f.url.path) {
                    text = try String(contentsOf: f.url, encoding: .utf8)       // never replace a file we cannot read
                }
                let new = adding(f.keys, to: f.section, in: text)
                guard new != text else { continue }
                try FileManager.default.createDirectory(at: f.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try new.write(to: f.url, atomically: true, encoding: .utf8)
            } catch { return "Could not change \(f.url.path): \(error.localizedDescription)" }
        }
        return nil
    }

    static func adding(_ keys: [(String, String)], to section: String, in text: String) -> String {
        var lines = text.isEmpty ? [] : text.components(separatedBy: "\n")
        let trimmed = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let head = lines.firstIndex(where: { trimmed($0).lowercased() == "[\(section.lowercased())]" }) else {
            while let last = lines.last, trimmed(last).isEmpty { lines.removeLast() }
            return (lines + ["[\(section)]"] + keys.map { "\($0)=\($1)" }).joined(separator: "\n") + "\n"
        }
        for (key, value) in keys {
            let end = lines[(head + 1)...].firstIndex { trimmed($0).hasPrefix("[") } ?? lines.count
            if let i = lines[(head + 1)..<end].firstIndex(where: {
                trimmed(String($0.prefix { $0 != "=" })).lowercased() == key.lowercased()
            }) {
                let now = trimmed(String(lines[i].drop { $0 != "=" }.dropFirst()))
                if now.lowercased() != value { lines[i] = "\(key)=\(value)" }
            } else {
                lines.insert("\(key)=\(value)", at: head + 1)
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// macOS keeps the answer about screen recording until an app restarts, and it ties the
/// permission to one build of an app that is not notarized.
enum ScreenPermission {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }
    private static var timer: Timer?

    /// An update of BGMMR loses the permission, and a full-screen game hides the warning in the menu bar.
    static func askAtLaunch() {
        if !allowed, !givenSinceLaunch() { request() }
    }

    /// Asks for the permission, and restarts BGMMR when the user gives it.
    static func request() {
        if givenSinceLaunch() { Updater.restart(); return }
        // An entry of an older build shows as "on" in System Settings but does not count. Remove
        // BGMMR's own entry, so that macOS asks again.
        if let id = Bundle.main.bundleIdentifier { _ = Updater.run("/usr/bin/tccutil", ["reset", "ScreenCapture", id]) }
        CGRequestScreenCaptureAccess()
        let end = Date() + 300
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { t in
            if Date() > end { t.invalidate() } else if givenSinceLaunch() { t.invalidate(); Updater.restart() }
        }
    }

    /// A new process gets the current answer.
    private static func givenSinceLaunch() -> Bool {
        guard let me = Bundle.main.executablePath else { return false }
        return Updater.run(me, ["--can-record"])
    }
}

/// Records the Hearthstone window during a match, and keeps only the last match: a video and a
/// page that plays it with checkpoints. The Mac's video chip does the encoding.
@available(macOS 13.0, *)
final class MatchRecorder: NSObject, SCStreamOutput, SCStreamDelegate {
    static let shared = MatchRecorder()

    static let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/BG last match")
    static let page = folder.appendingPathComponent("last-match.html")
    private static let video = folder.appendingPathComponent("last-match.mp4")
    private static let part = folder.appendingPathComponent("current-match.mp4")
    private static let width = 1280, fps: Int32 = 10, bitrate = 500_000        // about 110 MB for 30 minutes
    private static let endScreen: TimeInterval = 8                             // keep the placement in the video

    private static let quiet: TimeInterval = 10

    // Everything below is used only on this queue.
    private let queue = DispatchQueue(label: "net.bgmmr.recorder", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var log = MatchLog()
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var firstFrame: Double?                 // clock time of the first frame
    private var lastTime = CMTime.zero              // time of the last frame in the file
    private var lastImage: CVImageBuffer?
    private var lastPicture = Date()                // when macOS sent the last new picture
    private var pictures = 0                        // since the capture started
    private var patience = MatchRecorder.quiet      // seconds without a new picture before a new start
    private var window: CGWindowID = 0
    private var height = 0                          // of the video; a new window can have another shape
    private var recordedMatch = 0
    private var checkpoints = [MatchLog.Checkpoint]()
    private var stopAt: Date?
    private var busy = false                        // a capture is starting or a file is closing
    private var whenSaved = [() -> Void]()

    /// Shown in the menu.
    private(set) var isRecording = false

    private(set) var problem: String? { didSet { onProblem?() } }
    var onProblem: (() -> Void)?
    private var failedMatch = 0                     // do not try again in this match

    /// Starts or stops the work according to the setting.
    func refresh() {
        let on = Settings.recordMatch
        queue.async { [self] in
            if on, timer == nil {
                try? FileManager.default.createDirectory(at: MatchRecorder.folder, withIntermediateDirectories: true)
                log = MatchLog()
                log.read()
                recover()
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now(), repeating: 5, leeway: .seconds(1))
                t.setEventHandler { [weak self] in self?.tick() }
                t.resume()
                timer = t
            } else if !on, timer != nil {
                timer?.cancel(); timer = nil
                save {}
            }
        }
    }

    /// Closes the video file before the app quits. Calls back on the main thread, but not through
    /// the main queue: that queue stands still if one of its blocks asked the app to quit.
    func finish(_ done: @escaping () -> Void) {
        queue.async { [self] in
            timer?.cancel(); timer = nil
            save {
                RunLoop.main.perform(inModes: [.common, .default, .modalPanel], block: done)
                CFRunLoopWakeUp(CFRunLoopGetMain())
            }
        }
    }

    private func tick() {
        log.read()
        if writer != nil, log.match == recordedMatch { checkpoints = log.checkpoints }
        guard !busy else { return }
        repeatFrame()
        if let writer, writer.status == .failed { fail("the video could not be written"); return }
        if writer != nil, log.match != recordedMatch { save {}; return }        // the next match started already
        if log.inMatch {
            stopAt = nil
            if stream != nil, windowReplaced() || silent() { recapture(); return }
            if stream == nil, failedMatch != log.match, ScreenPermission.allowed { capture() }               // also after the window was replaced
        } else if writer != nil {
            if let stopAt { if Date() >= stopAt { save {} } } else { stopAt = Date() + MatchRecorder.endScreen }
        }
    }

    /// macOS does not say so when the window that it captures is gone, or when the game shows another one.
    private func windowReplaced() -> Bool {
        let all = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
        let shown = { (w: [CFString: Any]) in w[kCGWindowIsOnscreen] as? Bool ?? false }
        guard let mine = all.first(where: { $0[kCGWindowNumber] as? CGWindowID == window }) else { return true }
        if shown(mine) { return false }
        return all.contains { w in
            guard shown(w), w[kCGWindowOwnerPID] as? pid_t == mine[kCGWindowOwnerPID] as? pid_t,
                  let b = w[kCGWindowBounds] as? [String: Double] else { return false }
            return MatchRecorder.isGameSize(b["Width"] ?? 0, b["Height"] ?? 0)
        }
    }

    /// macOS can stop sending pictures without an error, and then only a new capture helps. A game that
    /// shows a still picture looks the same from here, so wait longer after each try.
    private func silent() -> Bool {
        guard Date().timeIntervalSince(lastPicture) > patience else { return false }
        NSLog("BGMMR: no new picture for \(Int(patience)) s, starting the capture again")
        patience = min(patience * 2, 60)
        return true
    }

    private static func isGameSize(_ width: Double, _ height: Double) -> Bool { width >= 640 && height >= 480 }

    private func recapture() {
        guard let old = stream else { return }
        busy = true
        stream = nil
        old.stopCapture { [self] _ in
            queue.async { [self] in if whenSaved.isEmpty { capture() } else { ready() } }
        }
    }

    private func capture() {
        busy = true
        SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) { [self] content, error in
            queue.async { [self] in
                let game = content?.windows.filter {
                    $0.owningApplication?.bundleIdentifier == kHearthstoneBundleID && MatchRecorder.isGameSize($0.frame.width, $0.frame.height)
                }.max {
                    // A window on the screen first, then the largest one
                    ($0.isOnScreen ? 1 : 0, $0.frame.width * $0.frame.height) < ($1.isOnScreen ? 1 : 0, $1.frame.width * $1.frame.height)
                }
                guard let game, timer != nil else { ready(); return }
                let c = SCStreamConfiguration()
                c.width = MatchRecorder.width
                if writer == nil { height = Int((Double(c.width) * game.frame.height / game.frame.width / 2).rounded()) * 2 }
                c.height = height
                c.scalesToFit = true
                c.minimumFrameInterval = CMTime(value: 1, timescale: MatchRecorder.fps)
                c.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange     // what the encoder uses
                c.capturesAudio = false
                c.queueDepth = 4                                                // one is kept in lastImage
                if #available(macOS 14.0, *) { c.ignoreShadowsSingleWindow = true }
                if #available(macOS 14.2, *) { c.includeChildWindows = false }      // the hidden title bar adds black bars
                do {
                    if writer == nil, MatchRecorder.freeSpace < 500_000_000 { ready(); fail("the disk is almost full"); return }
                    if writer == nil { try open() }
                    window = game.windowID
                    let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: game), configuration: c, delegate: self)
                    try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
                    s.startCapture { [self] error in
                        queue.async { [self] in
                            if let error { NSLog("BGMMR: cannot record: \(error)") } else { stream = s; lastPicture = Date(); pictures = 0 }
                            ready()
                        }
                    }
                } catch {
                    NSLog("BGMMR: cannot record: \(error)")
                    ready()
                }
            }
        }
    }

    /// Ends a busy phase, and does the save that was asked for in the meantime.
    private func ready() {
        busy = false
        setRecording(stream != nil)
        if !whenSaved.isEmpty { save {} }
    }

    /// Gives up on this match. The video of the match before stays.
    private func fail(_ reason: String) {
        NSLog("BGMMR: \(reason): \(String(describing: writer?.error))")
        failedMatch = log.match
        DispatchQueue.main.async { self.problem = reason }
        save {}
    }

    private func setRecording(_ on: Bool) { DispatchQueue.main.async { self.isRecording = on } }

    private static var freeSpace: Int64 {
        (try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage ?? .max
    }

    private func open() throws {
        setAside()
        let w = try AVAssetWriter(outputURL: MatchRecorder.part, fileType: .mp4)
        w.movieFragmentInterval = CMTime(value: 10, timescale: 1)               // the file plays also after a crash
        let i = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: MatchRecorder.width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: MatchRecorder.bitrate,
                                              AVVideoExpectedSourceFrameRateKey: MatchRecorder.fps,
                                              AVVideoMaxKeyFrameIntervalDurationKey: 5]])       // for quick jumps
        i.expectsMediaDataInRealTime = true
        w.add(i)
        guard w.startWriting() else { throw w.error ?? CocoaError(.fileWriteUnknown) }
        writer = w; input = i; firstFrame = nil; lastTime = .zero; lastImage = nil; stopAt = nil
        recordedMatch = log.match
        checkpoints = log.checkpoints
        DispatchQueue.main.async { self.problem = nil }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, b.isValid, b.imageBuffer != nil, let writer, let input,
              let info = CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              info.first?[.status] as? Int == SCFrameStatus.complete.rawValue else { return }
        lastPicture = Date()
        pictures += 1
        if pictures == 20 { patience = MatchRecorder.quiet }                    // the capture works again
        if firstFrame == nil {
            writer.startSession(atSourceTime: b.presentationTimeStamp)
            let age = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()) - b.presentationTimeStamp)
            firstFrame = MatchRecorder.clock(Date() - age)
        }
        // A repeated frame can be newer than this one, and the file needs rising times. Then this
        // picture is written with the next repeated frame.
        lastImage = b.imageBuffer
        if b.presentationTimeStamp > lastTime, input.isReadyForMoreMediaData, input.append(b) {
            lastTime = b.presentationTimeStamp
        }
    }

    /// A still picture sends no frames. Write the last one again, so that the video keeps its length.
    private func repeatFrame() {
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        guard let writer, writer.status == .writing, let input, input.isReadyForMoreMediaData, let lastImage,
              CMTimeGetSeconds(now - lastTime) > 1 else { return }
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: lastImage, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: now, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: lastImage, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &copy)
        if let copy, input.append(copy) { lastTime = now }
    }

    func stream(_ s: SCStream, didStopWithError error: Error) {
        queue.async { [self] in
            NSLog("BGMMR: capture stopped: \(error)")
            if stream === s { stream = nil; setRecording(false) }               // the next tick starts it again
        }
    }

    private func save(_ done: @escaping () -> Void) {
        whenSaved.append(done)
        guard !busy else { return }
        let callbacks = whenSaved
        whenSaved = []
        guard let writer else { callbacks.forEach { $0() }; return }
        busy = true
        let close = { [self] in
            repeatFrame()
            input?.markAsFinished()
            guard let start = firstFrame, writer.status == .writing else {
                if writer.status == .writing { writer.cancelWriting() }
                try? FileManager.default.removeItem(at: MatchRecorder.part)
                closed(callbacks)
                return
            }
            writer.finishWriting { [self] in
                queue.async { [self] in
                    if writer.status == .completed { keep(checkpoints, from: start) }
                    else {
                        NSLog("BGMMR: video not saved: \(String(describing: writer.error))")
                        try? FileManager.default.removeItem(at: MatchRecorder.part)
                    }
                    closed(callbacks)
                }
            }
        }
        if let stream { stream.stopCapture { [self] _ in queue.async(execute: close) } } else { close() }
    }

    private func closed(_ callbacks: [() -> Void]) {
        writer = nil; input = nil; stream = nil; lastImage = nil; stopAt = nil
        callbacks.forEach { $0() }
        ready()
    }

    /// Replaces the old video and its page.
    private func keep(_ points: [MatchLog.Checkpoint], from start: Double) {
        guard rename(MatchRecorder.part.path, MatchRecorder.video.path) == 0 else {
            NSLog("BGMMR: cannot replace the old video"); return
        }
        guard let template = Bundle.main.url(forResource: "player", withExtension: "html"),
              let html = try? String(contentsOf: template, encoding: .utf8) else { return }
        let page = html.replacingOccurrences(of: "/*POINTS*/[]", with: MatchRecorder.json(points, from: start))
            .replacingOccurrences(of: "VERSION", with: "\(Int(Date().timeIntervalSince1970))")
        try? page.write(to: MatchRecorder.page, atomically: true, encoding: .utf8)
    }

    /// A video that a crash left behind.
    private func recover() {
        guard !log.inMatch, let born = MatchRecorder.born(MatchRecorder.part) else { return }
        if born.size > MatchRecorder.smallest { keep(log.checkpoints, from: MatchRecorder.clock(born.date)) }
        else { try? FileManager.default.removeItem(at: MatchRecorder.part) }
    }

    /// If BGMMR restarts during a match, the video before that is a part of the same match. Keep it
    /// as "last-match-part-1.mp4". Parts of older matches go.
    private func setAside() {
        let fm = FileManager.default
        let part = { (n: Int) in MatchRecorder.folder.appendingPathComponent("last-match-part-\(n).mp4") }
        let start = log.began.map { began -> Date in
            let now = Date(), ago = (MatchRecorder.clock(now) - began + 86_400).truncatingRemainder(dividingBy: 86_400)
            return now - ago
        }
        let ofThisMatch = { (u: URL) -> Bool in
            guard let start, let born = MatchRecorder.born(u) else { return false }
            return born.date >= start && born.size > MatchRecorder.smallest
        }
        var n = 1
        while fm.fileExists(atPath: part(n).path) {
            if !ofThisMatch(part(n)) { try? fm.removeItem(at: part(n)) }
            n += 1
        }
        for url in [MatchRecorder.video, MatchRecorder.part] where ofThisMatch(url) {
            var free = 1
            while fm.fileExists(atPath: part(free).path) { free += 1 }
            try? fm.moveItem(at: url, to: part(free))
        }
        try? fm.removeItem(at: MatchRecorder.part)
    }

    private static let smallest = 100_000           // bytes; less than this is not worth keeping
    private static func born(_ url: URL) -> (date: Date, size: Int)? {
        guard let info = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = info[.size] as? Int, let date = info[.creationDate] as? Date else { return nil }
        return (date, size)
    }

    /// Checkpoints as seconds of video. The shop is on the screen about a second before its log line.
    static func json(_ points: [MatchLog.Checkpoint], from start: Double) -> String {
        let items = points.compactMap { p -> String? in
            let t = (p.clock - start + 129_600).truncatingRemainder(dividingBy: 86_400) - 43_200     // also across midnight
            guard t > -60 else { return nil }                                                       // before the video
            let time = String(format: "%.1f", max(0, p.warp == nil ? t - 1 : t))
            return "{\"t\":\(time),\"turn\":\(p.turn)" + (p.warp.map { ",\"warp\":\($0)" } ?? "") + "}"
        }
        return "[" + items.joined(separator: ",") + "]"
    }

    static func clock(_ date: Date) -> Double {
        let c = Calendar.current.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        return Double(c.hour! * 3600 + c.minute! * 60 + c.second!) + Double(c.nanosecond!) / 1e9
    }
}
