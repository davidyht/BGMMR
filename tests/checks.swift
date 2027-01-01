import AVFoundation
import Cocoa

private var failed = 0
private func check(_ name: String, _ ok: Bool, _ note: String = "") {
    print(ok ? "PASS" : "FAIL", name, note)
    if !ok { failed += 1 }
}

/// Does each checkpoint show its own turn? The fake game shows one color for each turn.
func checkVideos(_ run: String) -> Never {
    struct Point: Decodable { var t: Double; var turn: Int; var warp: Int? }
    let want: [(name: String, turns: [Int], warps: [Int], seconds: Double)] = [
        ("normal", [1, 2, 3, 4, 5], [3], 18), ("still", [1, 2, 3, 4, 5], [3], 18), ("back2back", [1, 2, 3], [3], 10),
        ("reopen", [1, 2, 3, 4], [], 21), ("silent", [1, 2, 3, 4], [], 21), ("quit", [1, 2], [], 7), ("toggle", [1, 2], [], 5), ("emptied", [1, 2], [], 7),
        ("resize", [1, 2, 3, 4], [], 14), ("long", [1, 2, 3, 4, 5, 6, 7, 8], [], 46), ("crashend", [1, 2], [], 15), ("crash", [1, 2, 3], [], 3)]
    let video = { (u: URL) in CMTimeGetSeconds(AVURLAsset(url: u).duration) }
    for w in want {
        let out = URL(fileURLWithPath: "\(run)/\(w.name)/out"), mp4 = out.appendingPathComponent("last-match.mp4")
        let html = (try? String(contentsOf: out.appendingPathComponent("last-match.html"), encoding: .utf8)) ?? ""
        guard let a = html.range(of: "const P = "), let b = html.range(of: "], v", range: a.upperBound..<html.endIndex),
              let points = try? JSONDecoder().decode([Point].self, from: Data((html[a.upperBound..<b.lowerBound] + "]").utf8)) else {
            check(w.name, false, "no page"); continue
        }
        let length = video(mp4), g = AVAssetImageGenerator(asset: AVURLAsset(url: mp4))
        g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        var wrong = [String]()
        for p in points where !(w.name == "crash" && p.turn < 3) {         // turns 1 and 2 are in the first part
            // In "still" the capture starts again now and then, and a picture can be up to 1 s late.
            let t = p.t + (p.warp == nil ? 1.6 : 0.6) + (w.name == "still" ? 1 : 0)
            guard let image = try? g.copyCGImage(at: CMTime(seconds: t, preferredTimescale: 600), actualTime: nil),
                  let c = NSBitmapImageRep(cgImage: image).colorAt(x: image.width / 5, y: image.height * 2 / 5) else {
                wrong.append("turn \(p.turn): no picture at \(t)"); continue
            }
            let shown = (c.redComponent > 0.5 ? 1 : 0) | (c.greenComponent > 0.5 ? 2 : 0) | (c.blueComponent > 0.5 ? 4 : 0)
            let color = [0: 0, 1: 1, 2: 2, 4: 3, 3: 4, 6: 5, 5: 6, 7: 7][shown]!
            if color != p.turn % 8 { wrong.append("turn \(p.turn): shows \(color)") }
        }
        let ok = wrong.isEmpty && points.map { $0.turn } == w.turns && points.filter { $0.warp != nil }.map { $0.turn } == w.warps && length >= w.seconds
        check(w.name, ok, String(format: "%.1f s ", length) + "turns \(points.map { $0.turn }) \(wrong.joined(separator: ", "))")
        if w.name == "crash" {
            let first = video(out.appendingPathComponent("last-match-part-1.mp4"))
            check("crash keeps the first part", first >= 15, String(format: "%.1f s", first))
        }
    }
    for n in ["fill", "nospace"] {
        let old = try? String(contentsOfFile: "\(run)/\(n)/out/last-match.mp4", encoding: .utf8)
        check("\(n) keeps the old video", old == "old\n")
        check("\(n) leaves no rest", !FileManager.default.fileExists(atPath: "\(run)/\(n)/out/current-match.mp4"))
    }
    exit(failed == 0 ? 0 : 1)
}

/// The list follows the game's leaderboard, not the ratings.
func lobbyTests() {
    func p(_ n: String, _ place: Int, _ hero: String? = nil, out: Bool = false) -> LobbyPlayer { LobbyPlayer(name: n, place: place, hero: hero, out: out) }
    func names(_ l: [LobbyPlayer]) -> String { l.map { $0.name }.joined(separator: ",") }
    let start = [p("A", 1), p("Me", 2), p("B", 3)]
    check("the first reading stays as it is", MmrModel.merge([], start, me: "Me") == start)
    check("a new order replaces the old one", names(MmrModel.merge(start, [p("B", 1), p("A", 2), p("Me", 3)], me: "Me")) == "B,A,Me")
    check("a player without a visible name stays", names(MmrModel.merge(start, [p("B", 1), p("Me", 3)], me: "Me")) == "B,A,Me")
    check("new opponents are a new game", names(MmrModel.merge(start, [p("C", 1), p("Me", 2)], me: "Me")) == "C,Me")
    check("only the user is visible: keep the opponents", names(MmrModel.merge(start, [p("Me", 1)], me: "Me")) == "Me,A,B")
    check("state changes arrive", MmrModel.merge(start, [p("A", 1, "Hero", out: true)], me: "Me")[0] == p("A", 1, "Hero", out: true))
    check("JSON", LobbyPlayer(["name": " A ", "place": 4, "hero": "Two\nlines", "out": true]) == p("A", 4, "Two lines", out: true)
          && LobbyPlayer(["name": "A", "place": 4]) == p("A", 4) && LobbyPlayer(["name": " ", "place": 1]) == nil && LobbyPlayer(["name": "A"]) == nil)
    let rows = RankService.shared.entries(for: [p("Low", 1, "H"), p("me", 2), p("Top", 3, out: true)], me: "Me", myRating: 9000, region: .us, duos: false)
    check("rows keep the order, hero, state and own rating", rows.map { $0.name } == ["Low", "me", "Top"] && rows.map { $0.isMe } == [false, true, false]
          && rows[1].rating == 9000 && rows[0].hero == "H" && rows.map { $0.isOut } == [false, false, true] && rows.map { $0.place } == [1, 2, 3])
}

func logicTests() -> Never {
    lobbyTests()
    let fm = FileManager.default
    let keys = [("LogLevel", "1"), ("FilePrinting", "true"), ("Verbose", "true")]
    let add = { (t: String) in GameLogSetup.adding(keys, to: "Power", in: t) }
    let full = "[Power]\nLogLevel=1\nFilePrinting=true\nVerbose=true\n"
    check("empty file", add("") == full)
    check("a complete file stays the same", add(full) == full)
    check("twice is the same as once", add(add("[Zone]\nLogLevel=1")) == add("[Zone]\nLogLevel=1"))
    check("other sections stay", add("[Zone]\nLogLevel=1\n") == "[Zone]\nLogLevel=1\n" + full)
    check("off becomes on", add("[Power]\nLogLevel=1\nFilePrinting=false\nVerbose=false\n[Zone]\nFilePrinting=false")
          == "[Power]\nLogLevel=1\nFilePrinting=true\nVerbose=true\n[Zone]\nFilePrinting=false")
    let windows = "[power] \r\nloglevel = 1\r\nFilePrinting = True\r\nVerbose=TRUE\r\n"
    check("Windows line ends, spaces and case", add(windows) == windows)

    // A Mac that never had a tracker
    check("a new Mac needs both files", GameLogSetup.missing.count == 2)
    try! fm.createDirectory(at: GameLogSetup.missing[1].deletingLastPathComponent(), withIntermediateDirectories: true)
    check("setup works", GameLogSetup.apply() == nil && GameLogSetup.missing.isEmpty)

    let shown = "PowerTaskList.DebugPrintPower() -     TAG_CHANGE Entity=GameEntity tag="
    let game = " GameState.DebugPrintGame() - GameType=GT_"
    let root = NSTemporaryDirectory() + "bgmmr-logic", path = root + "/Hearthstone_1/Power.log"
    try! fm.createDirectory(atPath: root + "/Hearthstone_1", withIntermediateDirectories: true)
    let read = { (d: Data) -> MatchLog in fm.createFile(atPath: path, contents: d); var l = MatchLog(); l.read(logsDir: root); return l }
    let text = { (l: MatchLog) in "\(l.match) \(l.inMatch) \(l.checkpoints)" }

    var lines = ["D 12:00:00.5 " + game + "BATTLEGROUNDS "]
    for n in 1...26 {
        lines.append("D 12:\(10 + n):00.5 " + shown + "TURN value=\(n) ")
        if n == 11 || n == 17 { lines.append("D 12:\(10 + n):01.5 " + shown + "BACON_ALT_TAVERN_IN_PROGRESS value=1 ") }
        for _ in 0..<200 { lines.append("D 12:\(10 + n):02.5 GameState.DebugPrintPower() - 时空扭曲 TAG_CHANGE Entity=\(Int.random(in: 1...999))") }
    }
    let match = Data((lines.joined(separator: "\n") + "\n").utf8), whole = read(match)
    check("13 turns, and the warps in turns 6 and 9", whole.checkpoints.count == 13 && whole.checkpoints.filter { $0.warp != nil }.map { $0.turn } == [6, 9])
    fm.createFile(atPath: path, contents: nil)
    let h = FileHandle(forWritingAtPath: path)!
    var pieces = MatchLog(), i = 0
    while i < match.count { let n = min(Int.random(in: 1...900), match.count - i); h.write(match[i..<i + n]); i += n; pieces.read(logsDir: root) }
    check("small pieces give the same result", text(pieces) == text(whole))
    check("other game modes are ignored", !read(Data(("D 12:00:00.5 " + game + "RANKED \n").utf8)).inMatch)
    let bits = ["D 12:00:01.5 ", "D 99:99 ", "", "\n", "\r\n", shown + "TURN value=", shown + "TURN value=3 ", shown + "TURN value=99999999999999999999999 ",
                shown + "BACON_ALT_TAVERN_IN_PROGRESS value=1", shown + "STATE value=COMPLETE", game + "BATTLEGROUNDS", game + "BATTLEGROUNDS_DUO\n", "时空扭曲", "\u{0}", "D : : "]
    for _ in 0..<400 {
        var d = Data()
        for _ in 0..<Int.random(in: 1...80) { d += Data(bits.randomElement()!.utf8); if Int.random(in: 0..<9) == 0 { d.append(UInt8.random(in: 0...255)) } }
        let l = read(d)
        if #available(macOS 13.0, *) { _ = MatchRecorder.json(l.checkpoints, from: 43_200) }
    }
    check("400 damaged logs do not crash", true)
    var none = MatchLog(); none.read(logsDir: "/no/such/folder")
    check("no Hearthstone folder", !none.inMatch)
    if #available(macOS 13.0, *) {
        let p = [MatchLog.Checkpoint(turn: 1, warp: nil, clock: 86_390), MatchLog.Checkpoint(turn: 2, warp: 1, clock: 20)]
        check("a match across midnight", MatchRecorder.json(p, from: 86_380) == "[{\"t\":9.0,\"turn\":1},{\"t\":40.0,\"turn\":2,\"warp\":1}]")
    }
    exit(failed == 0 ? 0 : 1)
}
