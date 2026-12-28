#!/bin/bash
# Tests the recorder. The windows part opens fake game windows on top of everything and changes
# Hearthstone's log settings, so it runs only on GitHub's Macs.
[ "$GITHUB_ACTIONS" = true ] || { echo "This test runs only on GitHub Actions."; exit 1; }
set -e
cd "$(dirname "$0")/.."
T="$PWD/build/test"; rm -rf "$T"; mkdir -p "$T/src"
cp tests/*.swift "$T/src/"; for f in Sources/*.swift; do [ "$f" = Sources/main.swift ] || cp "$f" "$T/src/"; done
# The fake game is a window of the test itself: this needs no screen recording permission.
python3 - "$T/src/Recorder.swift" <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
E = 'ProcessInfo.processInfo.environment'
for a, b in [
    ('FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Movies/BG last match")', f'URL(fileURLWithPath: {E}["OUT"]!)'),
    ('repeating: 5, leeway', 'repeating: 1, leeway'), ('endScreen: TimeInterval = 8', 'endScreen: TimeInterval = 1'),
    ('static var allowed: Bool { CGPreflightScreenCaptureAccess() }', 'static var allowed: Bool { true }'),
    ('SCShareableContent.getExcludingDesktopWindows(true, onScreenWindowsOnly: false) {', 'SCShareableContent.getCurrentProcessShareableContent {'),
    ('$0.owningApplication?.bundleIdentifier == kHearthstoneBundleID', '$0.owningApplication?.processID == getpid()'),
    ('width >= 640 && height >= 480', 'width >= 60 && height >= 60'),
    ('Bundle.main.url(forResource: "player", withExtension: "html")', 'Optional(URL(fileURLWithPath: "Resources/player.html"))'),
    ('quiet: TimeInterval = 10', 'quiet: TimeInterval = 2'), ('private var stream: SCStream?', 'var stream: SCStream?'),
    ('smallest = 100_000', 'smallest = 1_000'),
    ('< 500_000_000', f'< (Int64({E}["THR"] ?? "") ?? 500_000_000)'),
    ('bitrate = 500_000', f'bitrate = Int({E}["RATE"] ?? "500000")!')]:
    assert s.count(a) == 1, (s.count(a), a)
    s = s.replace(a, b)
open(p, 'w').write(s)
PY
swiftc -O -target arm64-apple-macos14.4 "$T"/src/*.swift -o "$T/t" -framework Cocoa 2>&1 | grep error: || true
"$T/t" logic -hearthstonePath "$T/new/Hearthstone.app"

one() {     # name of the folder, situation
  mkdir -p "$T/run/$1"; local out="${OUTDIR:-$T/run/$1/out}"; mkdir -p "$out"
  [ -f "$out/last-match.mp4" ] || echo old > "$out/last-match.mp4"
  rm -f "$T/t-$1"; cp "$T/t" "$T/t-$1"       # macOS stops a program whose file was overwritten
  [ "$1" != still ] || export STILL=1
  OUT="$out" "$T/t-$1" "${2:-$1}" -hearthstonePath "$T/run/$1/Hearthstone.app" 2>>"$T/run/$1/err.txt" || true
}
for v in fill nospace; do
  hdiutil create -quiet -size 16m -fs APFS -volname "bg$v" "$T/$v.dmg"; mkdir -p "$T/vol$v"
  hdiutil attach -quiet -nobrowse -mountpoint "$T/vol$v" "$T/$v.dmg"
done
# Four at a time, so that a small machine keeps up.
i=0; for n in normal still reopen; do IDX=$i one $n & i=$((i+1)); done
(export IDX=3; one crash; one crash recover) & wait
i=4; for n in quit toggle emptied; do IDX=$i one $n & i=$((i+1)); done
(export IDX=7; one crashend; one crashend recoverend) & wait
IDX=8 one resize & IDX=9 one back2back & IDX=10 FPS=60 one long & IDX=6 one silent &
(export IDX=11; OUTDIR="$T/volnospace" one nospace; OUTDIR="$T/volfill" THR=0 RATE=40000000 FPS=30 NOISE=1 one fill) & wait
for v in fill nospace; do mkdir -p "$T/run/$v/out"; cp "$T/vol$v"/*match* "$T/run/$v/out/"; hdiutil detach -quiet "$T/vol$v"; done
echo; "$T/t" check "$T/run" || { grep -h BGMMR "$T"/run/*/err.txt | cut -c1-300 | sort | uniq -c | head -20; exit 1; }
