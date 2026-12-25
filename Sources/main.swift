import Cocoa

// Hourly launchd run: record the leaderboard and exit. Must come before the
// single-instance guard, because it also has to work while the app is open.
if CommandLine.arguments.contains("--update-history") { BackgroundUpdate.run() }

// Same as the menu item, for scripts.
if CommandLine.arguments.contains("--enable-background-updates") {
    if let error = BackgroundUpdate.install() { print(error); exit(1) }
    exit(0)
}

// Single-instance guard: if another BGMMR is already running, bring it
// forward and exit so we never end up with two menu-bar items / panels.
if let me = Bundle.main.bundleIdentifier {
    let others = NSRunningApplication.runningApplications(withBundleIdentifier: me)
        .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
    if let existing = others.first {
        existing.activate(options: [.activateAllWindows])
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // menu-bar agent app, no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()
