// Stress test of Sources/Recorder.swift with a fake game window. It opens windows on top of
// everything, so tests/run.sh runs it only on GitHub's Macs.
import Cocoa
import AVFoundation
import Metal
import QuartzCore
let env = ProcessInfo.processInfo.environment, what = CommandLine.arguments[1]
if what == "logic" { logicTests() }
if what == "check" { checkVideos(CommandLine.arguments[2]) }
let logDir = AutoStart.logsDir() + "/Hearthstone_2026_01_01_00_00_00", logPath = logDir + "/Power.log"
try! FileManager.default.createDirectory(atPath: logDir, withIntermediateDirectories: true)
if !FileManager.default.fileExists(atPath: logPath) { FileManager.default.createFile(atPath: logPath, contents: nil) }
let out = FileHandle(forWritingAtPath: logPath)!; out.seekToEndOfFile()
let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "HH:mm:ss.SSS"
func line(_ s: String) { out.write("D \(f.string(from: Date()))0000 \(s)\n".data(using: .utf8)!) }
let shown = "PowerTaskList.DebugPrintPower() -     TAG_CHANGE Entity=GameEntity tag="
let colors: [NSColor] = [.black, .red, .green, .blue, .yellow, .cyan, .magenta, .white]
var color = 0
final class V: NSView {
    var n = 0; let dev = MTLCreateSystemDefaultDevice()!; lazy var q = dev.makeCommandQueue()!; let ml = CAMetalLayer(), W = 240, H = 136
    lazy var buf = dev.makeBuffer(length: W * H * 4, options: .storageModeShared)!
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; ml.device = dev; ml.framebufferOnly = false; ml.pixelFormat = .bgra8Unorm; ml.drawableSize = CGSize(width: W, height: H); layer = ml }
    required init?(coder: NSCoder) { nil }
    func paint() {
        n += 1; if env["STILL"] != nil && n > 5 && colorDrawn == color { return }; colorDrawn = color
        guard let d = ml.nextDrawable(), let c = q.makeCommandBuffer(), let e = c.makeBlitCommandEncoder() else { return }
        let k = colors[color % 8].usingColorSpace(.deviceRGB)!, px = buf.contents().bindMemory(to: UInt32.self, capacity: W * H)
        let v = UInt32(255) << 24 | UInt32(k.redComponent * 255) << 16 | UInt32(k.greenComponent * 255) << 8 | UInt32(k.blueComponent * 255)
        let noise = env["NOISE"] != nil
        for i in 0..<W * H { px[i] = noise ? UInt32.random(in: 0...0xffffff) | 0xff000000 : v }
        for y in 4..<16 { for x in 0..<16 { px[y * W + (x + n * 5) % W] = 0xff808080 } }
        e.copy(from: buf, sourceOffset: 0, sourceBytesPerRow: W * 4, sourceBytesPerImage: W * H * 4, sourceSize: MTLSize(width: W, height: H, depth: 1), to: d.texture, destinationSlice: 0, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        e.endEncoding(); c.present(d); c.commit()
    }
    var colorDrawn = -1
}
var win: NSWindow!
let idx = Int(env["IDX"] ?? "0")!
let screen = NSScreen.screens[0]
func window(_ w: CGFloat, _ h: CGFloat) {
    let o = screen.visibleFrame.origin
    win = NSWindow(contentRect: NSRect(x: o.x + 10 + CGFloat(idx % 4) * 250, y: o.y + 10 + CGFloat(idx / 4) * 150, width: w / 4, height: h / 4), styleMask: [.borderless], backing: .buffered, defer: false)
    win.isReleasedWhenClosed = false; win.contentView = V(); win.level = .floating; win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; win.ignoresMouseEvents = true; win.orderFrontRegardless()
}
func begin() { color = 0; line("GameState.DebugPrintGame() - GameType=GT_BATTLEGROUNDS") }
func turn(_ n: Int, warp: Bool = false) { color = n; line(shown + "TURN value=\(n * 2 - 1) "); if warp { line(shown + "BACON_ALT_TAVERN_IN_PROGRESS value=1 ") } }
func end() { line(shown + "STATE value=COMPLETE ") }
func wait(_ s: Double) { let e = Date() + s; while Date() < e { if let v = NSApp.nextEvent(matching: .any, until: min(e, Date() + 0.05), inMode: .default, dequeue: true) { NSApp.sendEvent(v) } } }
let r = MatchRecorder.shared
func done(_ note: String = "") -> Never { let t = Date(); var ok = false; r.finish { ok = true }; while !ok && Date().timeIntervalSince(t) < 15 { wait(0.02) }
    print("\(what): finish \(ok ? String(format: "%.2f s", Date().timeIntervalSince(t)) : "NEVER"), problem: \(r.problem ?? "none") \(note)"); exit(ok ? 0 : 1) }
func rss() -> Int { let p = Process(), o = Pipe(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-o", "rss=", "-p", "\(getpid())"]; p.standardOutput = o; try! p.run(); p.waitUntilExit(); return Int(String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0 }
func match(_ turns: Int, _ each: Double) { begin(); wait(4); for n in 1...turns { turn(n, warp: n == 3); wait(each) }; end() }

NSApplication.shared.setActivationPolicy(.accessory); NSApp.finishLaunching()
window(960, 540); Timer.scheduledTimer(withTimeInterval: 1 / Double(env["FPS"] ?? "10")!, repeats: true) { _ in (win.contentView as! V).paint() }
if what == "recoverend" { end() }
UserDefaults.standard.set(true, forKey: "recordMatch"); r.refresh(); wait(1)
switch what {
case "normal", "still": match(5, 3); wait(5); done()
case "back2back": match(2, 2); match(4, 2); match(3, 3); wait(5); done()
case "reopen": begin(); wait(4); for n in 1...4 { turn(n); wait(2); win.close(); wait(1); window(960, 540); wait(2) }; end(); wait(5); done()
case "silent": begin(); wait(4); turn(1); wait(3); turn(2); wait(3)         // macOS stops sending pictures, without an error
    try! r.stream!.removeStreamOutput(r, type: .screen); wait(6); turn(3); wait(3); turn(4); wait(3); end(); wait(5); done()
case "quit": begin(); wait(4); turn(1); wait(3); turn(2); wait(3); done()
case "crash": begin(); wait(4); turn(1); wait(12); turn(2); wait(12); kill(getpid(), SIGKILL)
case "crashend": begin(); wait(4); turn(1); wait(12); turn(2); wait(12); kill(getpid(), SIGKILL)
case "recover": turn(3); wait(4); end(); wait(5); done()          // starts again in the same match
case "recoverend": wait(3); done()
case "toggle": begin(); wait(2); for i in 0..<40 { UserDefaults.standard.set(i % 2 == 1, forKey: "recordMatch"); r.refresh(); wait(Double.random(in: 0.01...0.7)) }; turn(1); wait(3); turn(2); wait(3); end(); wait(5); done()
case "emptied": begin(); wait(4); turn(1); wait(3); turn(2); wait(3); out.truncateFile(atOffset: 0); wait(5); done()
case "resize": begin(); wait(4); for (n, s) in [(1600, 700), (700, 900), (960, 540), (1300, 500)].enumerated() { turn(n + 1); win.setContentSize(NSSize(width: s.0 / 6, height: s.1 / 6)); wait(3) }; end(); wait(5); done()
case "fill", "nospace": match(4, 5); wait(4); done()
case "long": begin(); wait(8); let a = rss(); for n in 1...8 { turn(n); wait(5) }; let b = rss(); end(); wait(4); done("memory \(a / 1024) -> \(b / 1024) MB")
default: fatalError()
}
