import Foundation

/// Reads facts from the log files that Hearthstone writes by default.
enum GameLog {
    /// The region of the last login, e.g. from "I 01:14:21.8874350 Region: US". Hearthstone
    /// makes a new log folder at each start; `since` ignores folders from earlier starts.
    static func region(since: Date? = nil) -> Region? {
        let logs = URL(fileURLWithPath: AutoStart.logsDir())
        let folders = (try? FileManager.default.contentsOfDirectory(at: logs, includingPropertiesForKeys: [.creationDateKey])) ?? []
        // The folder names contain the start time, so they sort by age.
        guard let newest = folders.filter({ $0.lastPathComponent.hasPrefix("Hearthstone_") })
            .max(by: { $0.lastPathComponent < $1.lastPathComponent }) else { return nil }
        if let since {
            guard let created = (try? newest.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
                  created > since.addingTimeInterval(-30) else { return nil }
        }
        guard let file = try? FileHandle(forReadingFrom: newest.appendingPathComponent("Hearthstone.log")) else { return nil }
        defer { try? file.close() }
        // The login is near the start of the file.
        return region(in: String(decoding: file.readData(ofLength: 1 << 20), as: UTF8.self))
    }

    static func region(in log: String) -> Region? {
        let marker = " Region: "
        guard let line = log.split(whereSeparator: \.isNewline).last(where: { $0.contains(marker) }),
              let range = line.range(of: marker, options: .backwards) else { return nil }
        // The names that the game uses. Korea and Taiwan share the Asia-Pacific leaderboard.
        switch line[range.upperBound...].trimmingCharacters(in: .whitespaces) {
        case "US": return .us
        case "EU": return .eu
        case "KR", "TW": return .ap
        case "CN": return .cn
        default: return nil
        }
    }
}
