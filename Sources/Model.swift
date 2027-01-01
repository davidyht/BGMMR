import Foundation

/// A player as the game's own leaderboard (on the left of the board) shows them.
struct LobbyPlayer: Equatable {
    var name: String
    var place: Int              // in duos, both players of a team have the same place
    var hero: String?
    var out = false

    /// Without the number of the BattleTag, in lower case.
    var key: String { LobbyPlayer.key(name) }
    static func key(_ n: String) -> String {
        (n.split(separator: "#", maxSplits: 1).first.map(String.init) ?? n).lowercased()
    }
}

extension LobbyPlayer {
    init?(_ json: [String: Any]) {
        guard let name = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty,
              let place = json["place"] as? Int else { return nil }
        let hero = (json["hero"] as? String)?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        self.init(name: name, place: place, hero: hero?.isEmpty == false ? hero : nil, out: json["out"] as? Bool ?? false)
    }
}

/// Follows the players of this game and drives the panel. Thread-safe.
final class MmrModel {
    static let shared = MmrModel()
    private let lock = NSLock()
    private var players = [LobbyPlayer]()           // in the order of the game's leaderboard
    private var duos = false
    private var me: String?                         // shown as the user's own row
    private var myRatings = [String: Int]()         // "solo" and "duos", from the game
    private var emptyStreak = 0
    // Consecutive empty reads (~2s each) before we treat the game as over and clear.
    private static let emptyResetThreshold = 2
    private init() {}

    /// The new reading, plus known players whose name the game does not show at this moment.
    /// A lobby without any known player is a new game: then the old players go.
    static func merge(_ old: [LobbyPlayer], _ new: [LobbyPlayer], me: String?) -> [LobbyPlayer] {
        let keys = Set(new.map { $0.key }), mine = me.map { LobbyPlayer.key($0) }
        let others = { (p: LobbyPlayer) in p.key != mine }
        if new.contains(where: others), !old.contains(where: { others($0) && keys.contains($0.key) }) { return new }
        let all = new + old.filter { !keys.contains($0.key) }
        return all.enumerated().sorted { ($0.element.place, $0.offset) < ($1.element.place, $1.offset) }.map { $0.element }
    }

    func setState(players new: [LobbyPlayer], mode: String, me: String?, myRatings: [String: Int]) {
        guard Settings.enabled else { return }
        // No opponents visible (menu / between games). After a brief debounce, treat the
        // game as over and clear the list so the next game starts with a fresh panel.
        if new.isEmpty {
            lock.lock(); emptyStreak += 1; let streak = emptyStreak; let hadNames = !players.isEmpty; lock.unlock()
            if hadNames && streak >= MmrModel.emptyResetThreshold { reset() }
            return
        }

        lock.lock()
        emptyStreak = 0
        if mode == "duos" { duos = true } else if mode == "solo" { duos = false }
        let wasDuos = duos
        self.me = me
        self.myRatings = myRatings
        players = MmrModel.merge(players, new, me: me)
        lock.unlock()

        // Make sure the right leaderboard is loaded; refresh the panel when it arrives.
        RankService.shared.prefetch(region: Settings.region, duos: wasDuos) { [weak self] in
            self?.publish()
        }
        publish()
    }

    func publish() {
        lock.lock()
        let own = Set([self.me ?? "", Settings.ownName].filter { !$0.isEmpty }.map { LobbyPlayer.key($0) })
        let shown = Settings.showSelf ? players : players.filter { !own.contains($0.key) }
        let isDuos = duos, me = Settings.showSelf ? self.me : nil
        let myRating = myRatings[duos ? "duos" : "solo"]
        lock.unlock()
        guard shown.contains(where: { !own.contains($0.key) }) else { return }
        let entries = RankService.shared.entries(for: shown, me: me, myRating: myRating,
                                                 region: Settings.region, duos: isDuos)
        DispatchQueue.main.async { MmrPanel.shared.update(entries: entries) }
    }

    func reset() {
        lock.lock(); players.removeAll(); duos = false; emptyStreak = 0; lock.unlock()
        DispatchQueue.main.async { MmrPanel.shared.resetState() }
    }
}
