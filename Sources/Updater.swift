import Cocoa
import CryptoKit

/// Looks for a newer release on GitHub and installs it when the user asks for it.
/// Main queue only, apart from the download and install work.
final class Updater {
    static let shared = Updater()

    struct Release {
        var version: String     // without the leading "v"
        var zip: URL
        var sha256: String
    }

    private static let latestURL = URL(string: "https://api.github.com/repos/davidyht/BGMMR/releases/latest")!
    static let releasesPage = URL(string: "https://github.com/davidyht/BGMMR/releases/latest")!
    private static let checkInterval: TimeInterval = 24 * 3600

    private(set) var available: Release?
    private(set) var installing = false
    var onChange: (() -> Void)?
    private var timer: Timer?
    private init() {}

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: Updater.checkInterval, repeats: true) { [weak self] _ in
            self?.check { _ in }
        }
        check { _ in }
    }

    /// Calls back on the main queue with true if GitHub answered.
    func check(completion: @escaping (Bool) -> Void) {
        var req = URLRequest(url: Updater.latestURL, cachePolicy: .reloadIgnoringLocalCacheData)
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, _, _ in
            let latest = data.flatMap(Updater.parse)
            DispatchQueue.main.async {
                if let latest {
                    self.available = Updater.isNewer(latest.version, than: Updater.currentVersion) ? latest : nil
                    self.onChange?()
                }
                completion(latest != nil)
            }
        }.resume()
    }

    static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    static func parse(_ data: Data) -> Release? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]],
              let zip = assets.first(where: { $0["name"] as? String == "BGMMR.zip" }),
              let url = (zip["browser_download_url"] as? String).flatMap(URL.init(string:)),
              let digest = zip["digest"] as? String, digest.hasPrefix("sha256:") else { return nil }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag,
                       zip: url, sha256: String(digest.dropFirst("sha256:".count)))
    }

    // MARK: install

    private struct Failure: LocalizedError {
        var errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// Downloads the available release, replaces this app with it, and restarts. Calls back
    /// on the main queue only if it fails; the installed app is then unchanged.
    func install(onFailure: @escaping (String) -> Void) {
        guard let release = available, !installing else { return }
        installing = true
        onChange?()
        URLSession.shared.downloadTask(with: release.zip) { file, _, error in
            let result = Result {
                guard let file else { throw error ?? Failure("The download failed.") }
                try Updater.replaceApp(with: release, zip: file)
            }
            DispatchQueue.main.async {
                self.installing = false
                self.onChange?()
                switch result {
                case .success: Updater.restart()
                case .failure(let error): onFailure(error.localizedDescription)
                }
            }
        }.resume()
    }

    private static func replaceApp(with release: Release, zip: URL) throws {
        let hash = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe))
        guard hash.map({ String(format: "%02x", $0) }).joined() == release.sha256.lowercased() else {
            throw Failure("The download does not match the checksum on GitHub.")
        }

        // Work on the app's own volume, so the final replacement is a rename.
        let app = Bundle.main.bundleURL
        let fm = FileManager.default
        let work = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: work) }
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path]) else { throw Failure("Could not unpack the download.") }

        let new = work.appendingPathComponent("BGMMR.app")
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              info?["CFBundleShortVersionString"] as? String == release.version,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path]) else {
            throw Failure("The download is not a valid BGMMR \(release.version).")
        }
        _ = try fm.replaceItemAt(app, withItemAt: new)
    }

    /// Opens the new app after this process ends: the single-instance guard would stop it before.
    private static func restart() {
        LeaderboardReader.shared.stop()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open -g \"$2\"",
                       "sh", "\(ProcessInfo.processInfo.processIdentifier)", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil)
    }

    private static func run(_ tool: String, _ args: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
