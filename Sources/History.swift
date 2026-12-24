import Foundation

/// Remembers leaderboard ratings between loads, so the panel can show whether a player is
/// climbing or falling. No public API offers rating history, so BGMMR records its own:
/// one small JSON file per leaderboard in ~/Library/Application Support/BGMMR/history.
///
/// Each player has a list of runs, `[firstSeen, lastSeen, rating]` (unix seconds), oldest
/// first. A run grows while the rating stays the same.
struct RatingHistory {
    static let window = 7 * 86_400          // how far back "recent form" looks
    private static let bucket = 6 * 3_600   // keep at most two runs per bucket
    private static let minSpan = 3_600      // observe this long before calling a rating flat

    private struct File: Codable {
        var season: Int
        var players: [String: [[Int]]]
    }

    let directory: URL

    static let standard = RatingHistory(directory: FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("BGMMR/history"))

    /// Saves the ratings of one leaderboard load. Returns the rating change over the window
    /// for each player with enough history; a player seen for the first time has no entry.
    func record(_ ratings: [String: Int], board: String, season: Int, now: Date = Date()) -> [String: Int] {
        let url = directory.appendingPathComponent("\(board).json")
        let t = Int(now.timeIntervalSince1970)
        let windowStart = t - RatingHistory.window

        // Ratings reset with each season, so history from another season is meaningless.
        var players = [String: [[Int]]]()
        if let data = try? Data(contentsOf: url),
           let file = try? JSONDecoder().decode(File.self, from: data), file.season == season {
            players = file.players
                .mapValues { $0.filter { $0.count == 3 && $0[1] >= windowStart } }
                .filter { !$0.value.isEmpty }
        }

        var changes = [String: Int]()
        for (name, rating) in ratings {
            let runs = RatingHistory.append(rating, at: t, to: players[name] ?? [])
            players[name] = runs
            if runs.count > 1 {
                changes[name] = rating - runs[0][2]
            } else if t - runs[0][0] >= RatingHistory.minSpan {
                changes[name] = 0
            }
        }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(File(season: season, players: players)).write(to: url, options: .atomic)
        } catch { NSLog("BGMMR: could not save rating history: \(error)") }
        return changes
    }

    private static func append(_ rating: Int, at t: Int, to old: [[Int]]) -> [[Int]] {
        var runs = old
        if let last = runs.last, last[2] == rating {
            runs[runs.count - 1][1] = t
            return runs
        }
        // The bucket already has its first run and a later one: replace the later one.
        let n = runs.count
        if n >= 2, runs[n - 1][0] / bucket == t / bucket, runs[n - 2][0] / bucket == t / bucket {
            runs.removeLast()
        }
        runs.append([t, t, rating])
        return runs
    }
}
