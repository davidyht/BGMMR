import Foundation

// MARK: - Region

enum Region: String, CaseIterable {
    case us = "US"
    case eu = "EU"
    case ap = "AP"
    case cn = "CN"   // NetEase: a separate leaderboard API that lists only the top 500

    var label: String {
        switch self {
        case .us: return "Americas (NA)"
        case .eu: return "Europe (EU)"
        case .ap: return "Asia-Pacific (AP)"
        case .cn: return "China (CN)"
        }
    }
    /// Short tag for display (the API still uses rawValue, i.e. "US" for Americas).
    var short: String {
        switch self {
        case .us: return "NA"
        case .eu: return "EU"
        case .ap: return "AP"
        case .cn: return "CN"
        }
    }
}

// MARK: - Settings (UserDefaults)

enum Settings {
    private static let d = UserDefaults.standard

    static var firstRunDone: Bool {
        get { d.bool(forKey: "firstRunDone") }
        set { d.set(newValue, forKey: "firstRunDone") }
    }
    static var enabled: Bool {
        get { d.object(forKey: "enabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "enabled") }
    }
    static var region: Region {
        get { Region(rawValue: d.string(forKey: "region") ?? "") ?? .us }
        set { d.set(newValue.rawValue, forKey: "region") }
    }
    /// Follow the region that Hearthstone logs in to. `region` then holds the last one seen.
    static var regionAuto: Bool {
        get { d.bool(forKey: "regionAuto") }
        set { d.set(newValue, forKey: "regionAuto") }
    }
    /// Show the user's own row in the panel. People who entered their name in an older version
    /// did it to hide themselves, so they stay hidden.
    static var showSelf: Bool {
        get { d.object(forKey: "showSelf") as? Bool ?? ownName.isEmpty }
        set { d.set(newValue, forKey: "showSelf") }
    }
    /// Your BattleTag name (no #1234), entered in a version that could not read it from the game.
    static var ownName: String {
        get { d.string(forKey: "ownName") ?? "" }
        set { d.set(newValue, forKey: "ownName") }
    }
    /// Optional manual path to Hearthstone.app (used if auto-detection by bundle id fails).
    static var hearthstonePath: String {
        get { d.string(forKey: "hearthstonePath") ?? "" }
        set { d.set(newValue, forKey: "hearthstonePath") }
    }
    /// Latest season known to exist on the CN leaderboard (its API has no "current season").
    static var cnSeason: Int {
        get { max(d.integer(forKey: "cnSeason"), 20) }
        set { d.set(newValue, forKey: "cnSeason") }
    }
    static var autoStart: Bool {
        get { d.object(forKey: "autoStart") as? Bool ?? false }
        set { d.set(newValue, forKey: "autoStart") }
    }
    static var recordMatch: Bool {
        get { d.bool(forKey: "recordMatch") }
        set { d.set(newValue, forKey: "recordMatch") }
    }
    static var panelScale: Double {
        get { let v = d.double(forKey: "panelScale"); return v > 0 ? v : 1.0 }
        set { d.set(newValue, forKey: "panelScale") }
    }
    static var panelFrame: NSRect? {
        get {
            guard let s = d.string(forKey: "panelFrame") else { return nil }
            let p = s.split(separator: ",").compactMap { Double($0) }
            guard p.count == 4 else { return nil }
            return NSRect(x: p[0], y: p[1], width: p[2], height: p[3])
        }
        set {
            if let r = newValue {
                d.set("\(r.origin.x),\(r.origin.y),\(r.size.width),\(r.size.height)", forKey: "panelFrame")
            } else {
                d.removeObject(forKey: "panelFrame")
            }
        }
    }
}

// MARK: - Leaderboard service (public Blizzard and NetEase APIs)

final class RankService {
    static let shared = RankService()

    /// One region + mode leaderboard, as last loaded. Only touched on `queue`.
    private final class Board {
        var ratings = [String: Int]()                   // lowercased name -> rating
        var changes = [String: Int]()                   // lowercased name -> recent change
        var newcomers = Set<String>()                   // tracked, but not enough history yet
        var top = [(name: String, rating: Int)]()       // original casing, sorted desc
        var season = 0
        var complete = false                            // false: some pages are missing
        var loading = false
        var nextLoad = Date.distantPast
        var waiters = [() -> Void]()
    }

    private struct Page {
        var rows: [(name: String, rating: Int)]
        var totalPages: Int
        var season: Int
    }

    private struct Loaded {
        var rows: [String: (name: String, rating: Int)]  // by lowercased name
        var ambiguous: Set<String>                       // names shared by several players
        var season: Int
        var complete: Bool
    }

    private static let refreshInterval: TimeInterval = 15 * 60
    private static let retryInterval: TimeInterval = 60
    private static let blockedInterval: TimeInterval = 10 * 60
    private static let maxPages = 500
    private static let batchSize = 20                   // pages requested at the same time
    private static let cnPageSize = 25                  // fixed by the API

    private let queue = DispatchQueue(label: "bgmmr.rank")
    private var boards = [String: Board]()
    private let blockLock = NSLock()
    private var blockedUntil = [String: Date]()         // host -> when we may ask again
    private init() {}

    private static func mode(_ duos: Bool) -> String { duos ? "battlegroundsduo" : "battlegrounds" }

    private func board(_ region: Region, _ duos: Bool) -> Board {
        let key = "\(region.rawValue)-\(RankService.mode(duos))"
        if let b = boards[key] { return b }
        let b = Board()
        boards[key] = b
        return b
    }

    /// Panel rows for these players, highest rating first. `myRating` is the user's rating
    /// from the game: it is exact, and it exists also below the leaderboard's cutoff.
    func entries(for names: [String], me: String? = nil, myRating: Int? = nil,
                 region: Region, duos: Bool) -> [PanelEntry] {
        queue.sync {
            let b = board(region, duos)
            // Blizzard lists everyone from 8000 up; CN lists a fixed number of players.
            let cutoff = region == .cn ? b.top.last?.rating : 8000
            let unranked = b.top.isEmpty ? "…" : !b.complete ? "?" : cutoff.map { "<\($0)" } ?? "…"
            func row(_ name: String) -> PanelEntry {
                let key = (name.split(separator: "#", maxSplits: 1).first.map(String.init) ?? name).lowercased()
                return PanelEntry(name: name, rating: b.ratings[key], change: b.changes[key],
                                  isNew: b.newcomers.contains(key), unranked: unranked)
            }
            var rows = names.map(row)
            if let me {
                var mine = row(me)
                mine.isMe = true
                if let exact = myRating, exact > 0 {
                    // The leaderboard can be some minutes behind the game.
                    if let listed = mine.rating, let change = mine.change { mine.change = change + exact - listed }
                    mine.rating = exact
                }
                rows.append(mine)
            }
            return rows.sorted { ($0.rating ?? -1) > ($1.rating ?? -1) }
        }
    }

    /// Highest-rated players currently loaded (for the preview panel).
    func topPlayers(_ n: Int, region: Region) -> [PanelEntry] {
        queue.sync {
            let b = board(region, false)
            return b.top.prefix(n).map {
                let key = $0.name.lowercased()
                return PanelEntry(name: $0.name, rating: $0.rating, change: b.changes[key],
                                  isNew: b.newcomers.contains(key))
            }
        }
    }

    /// True if the board was loaded completely.
    func isLoaded(region: Region, duos: Bool) -> Bool { queue.sync { board(region, duos).complete } }

    /// True while the region's server refuses our requests.
    func isBlocked(_ region: Region) -> Bool { blockEnd(RankService.host(region)) != nil }

    /// When the region's server accepts requests again, or nil if it does not refuse them now.
    func blockedUntil(_ region: Region) -> Date? { blockEnd(RankService.host(region)) }

    /// Loads the leaderboard if it is missing or stale. Calls onLoaded on the main queue when
    /// the load ends, also if it failed; does not call it if the board is already fresh.
    func prefetch(region: Region, duos: Bool, onLoaded: @escaping () -> Void) {
        let mode = RankService.mode(duos)
        queue.async {
            let b = self.board(region, duos)
            if b.loading { b.waiters.append(onLoaded); return }
            guard Date() >= b.nextLoad else { return }
            b.loading = true
            b.waiters = [onLoaded]
            self.load(region: region, mode: mode) { loaded in
                self.queue.async {
                    if let loaded { self.store(loaded, in: b, name: "\(region.rawValue)-\(mode)") }
                    let ok = loaded?.complete ?? false
                    let wait = Date().addingTimeInterval(ok ? RankService.refreshInterval : RankService.retryInterval)
                    b.nextLoad = max(wait, self.blockEnd(RankService.host(region)) ?? wait)
                    b.loading = false
                    // Notify off the rank queue: the callbacks call entries(for:)/topPlayers,
                    // which use queue.sync and would trap on the queue we already own.
                    let waiters = b.waiters
                    b.waiters = []
                    DispatchQueue.main.async { waiters.forEach { $0() } }
                }
            }
        }
    }

    private func store(_ loaded: Loaded, in b: Board, name: String) {
        var top = loaded.rows.values.map { (name: $0.name, rating: $0.rating) }
        var oldChanges = [String: Int]()
        // Some pages failed: keep the previous rating of the players we did not get.
        if !loaded.complete && loaded.season == b.season {
            top += b.top.filter { loaded.rows[$0.name.lowercased()] == nil }
            oldChanges = b.changes.filter { loaded.rows[$0.key] == nil }
        }
        b.top = top.sorted { $0.rating > $1.rating }
        b.ratings = Dictionary(top.map { ($0.name.lowercased(), $0.rating) }, uniquingKeysWith: max)
        b.complete = loaded.complete || (b.complete && loaded.season == b.season)
        b.season = loaded.season
        // A shared name has no single rating to follow, so it gets no trend.
        let trackable = loaded.rows.filter { !loaded.ambiguous.contains($0.key) }.mapValues { $0.rating }
        let changes = RatingHistory.standard.record(trackable, board: name, season: loaded.season)
        b.newcomers = Set(trackable.keys).subtracting(changes.keys)
        b.changes = changes.merging(oldChanges) { new, _ in new }
    }

    // MARK: loading

    private func load(region: Region, mode: String, completion: @escaping (Loaded?) -> Void) {
        if region == .cn {
            loadCNFirstPage(mode: mode, season: Settings.cnSeason, previous: nil) { first in
                guard let first else { completion(nil); return }
                self.loadRest(after: first, completion: completion) { page, done in
                    self.get(RankService.cnURL(mode, first.season, page),
                             parse: { RankService.parseCN($0, season: first.season) }, completion: done)
                }
            }
            return
        }
        let fetch: (Int, @escaping (Page?) -> Void) -> Void = { page, done in
            self.get(RankService.globalURL(region, mode, page), parse: RankService.parseGlobal, completion: done)
        }
        fetch(1) { first in
            guard let first, !first.rows.isEmpty else { completion(nil); return }
            self.loadRest(after: first, completion: completion, fetch: fetch)
        }
    }

    /// The CN API needs a season number, and a season that has not started returns no rows.
    /// Step forward from the last known season until the next one is empty.
    private func loadCNFirstPage(mode: String, season: Int, previous: Page?, completion: @escaping (Page?) -> Void) {
        get(RankService.cnURL(mode, season, 1), parse: { RankService.parseCN($0, season: season) }) { page in
            guard let page, !page.rows.isEmpty else { completion(previous); return }
            Settings.cnSeason = season
            self.loadCNFirstPage(mode: mode, season: season + 1, previous: page, completion: completion)
        }
    }

    private func loadRest(after first: Page, completion: @escaping (Loaded?) -> Void,
                          fetch: @escaping (Int, @escaping (Page?) -> Void) -> Void) {
        var result = Loaded(rows: [:], ambiguous: [], season: first.season, complete: true)
        func add(_ page: Page) {
            for row in page.rows where !row.name.allSatisfy({ $0 == "*" }) {   // CN masks some names
                let key = row.name.lowercased()
                if let seen = result.rows[key] {
                    // The same rating twice is one player who moved between pages mid-load.
                    if seen.rating != row.rating { result.ambiguous.insert(key) }
                    if seen.rating >= row.rating { continue }
                }
                result.rows[key] = row
            }
        }
        add(first)
        let last = min(first.totalPages, RankService.maxPages)
        guard last > 1 else { completion(result); return }
        let lock = NSLock()
        // Batches, not one burst: a large board has about 300 pages, and the server blocks
        // clients that ask for too much. If it does, the first failed batch is the last one.
        func loadBatch(from start: Int) {
            let pages = start...min(start + RankService.batchSize - 1, last)
            let group = DispatchGroup()
            for page in pages {
                group.enter()
                fetch(page) { loaded in
                    lock.lock()
                    if let loaded { add(loaded) } else { result.complete = false }
                    lock.unlock()
                    group.leave()
                }
            }
            group.notify(queue: .global()) {
                if pages.upperBound == last || !result.complete { completion(result); return }
                loadBatch(from: pages.upperBound + 1)
            }
        }
        loadBatch(from: 2)
    }

    /// Fetches and parses one page. Retries once, but not if the server refuses us (403/429):
    /// then it leaves that host alone for a while.
    private func get(_ url: URL, retry: Bool = true, parse: @escaping (Data) -> Page?,
                     completion: @escaping (Page?) -> Void) {
        let host = url.host ?? ""
        if blockEnd(host) != nil { completion(nil); return }
        var req = URLRequest(url: url); req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, response, _ in
            if let page = data.flatMap(parse) { completion(page); return }
            if let code = (response as? HTTPURLResponse)?.statusCode, code == 403 || code == 429 {
                self.blockLock.lock()
                self.blockedUntil[host] = Date().addingTimeInterval(RankService.blockedInterval)
                self.blockLock.unlock()
                NSLog("BGMMR: \(host) refused the request (\(code)); waiting before the next try")
                completion(nil); return
            }
            guard retry else { completion(nil); return }
            self.get(url, retry: false, parse: parse, completion: completion)
        }.resume()
    }

    private func blockEnd(_ host: String) -> Date? {
        blockLock.lock(); defer { blockLock.unlock() }
        guard let end = blockedUntil[host], end > Date() else { return nil }
        return end
    }

    private static func host(_ region: Region) -> String {
        region == .cn ? "webapi.blizzard.cn" : "hearthstone.blizzard.com"
    }

    private static func globalURL(_ region: Region, _ mode: String, _ page: Int) -> URL {
        URL(string: "https://hearthstone.blizzard.com/en-us/api/community/leaderboardsData?region=\(region.rawValue)&leaderboardId=\(mode)&page=\(page)")!
    }

    private static func cnURL(_ mode: String, _ season: Int, _ page: Int) -> URL {
        URL(string: "https://webapi.blizzard.cn/hs-rank-api-server/api/game/ranks?page=\(page)&page_size=\(cnPageSize)&mode_name=\(mode)&season_id=\(season)")!
    }

    private static func parseGlobal(_ data: Data) -> Page? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lb = json["leaderboard"] as? [String: Any],
              let rows = lb["rows"] as? [[String: Any]] else { return nil }
        let total = (lb["pagination"] as? [String: Any])?["totalPages"] as? Int ?? 1
        return Page(rows: parseRows(rows, name: "accountid", rating: "rating"),
                    totalPages: total, season: json["seasonId"] as? Int ?? 0)
    }

    private static func parseCN(_ data: Data, season: Int) -> Page? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["code"] as? Int == 0,
              let body = json["data"] as? [String: Any],
              let total = body["total"] as? Int else { return nil }
        let rows = body["list"] as? [[String: Any]] ?? []
        return Page(rows: parseRows(rows, name: "battle_tag", rating: "score"),
                    totalPages: (total + cnPageSize - 1) / cnPageSize, season: season)
    }

    private static func parseRows(_ rows: [[String: Any]], name: String, rating: String) -> [(name: String, rating: Int)] {
        rows.compactMap { row in
            guard let n = row[name] as? String, let r = row[rating] as? Int else { return nil }
            return (name: n, rating: r)
        }
    }
}
