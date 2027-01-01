# BGMMR — Battlegrounds Opponent MMR

A tiny macOS menu-bar app that shows your **opponents' MMR** in Hearthstone Battlegrounds.
Standalone — works alongside HSTracker or any tracker, or none.

> *I'm a Battlegrounds lover stuck on a MacBook, and there's just no Mac tool to see your
> opponents' MMR — so I vibe-coded one. Hope it helps you climb! 💙*
>
> *Add me in game — **Runsheep#2637** — always happy to make Battlegrounds friends! 👋*

Currently supports the **NA, EU, AP, and CN** servers.

## What it does
- 🎯 Shows the **MMR of every opponent** in your Battlegrounds lobby, live during the match.
- 🏆 Lists the players in their **current place in the match**, like the game's own list on the left, each
  with their **hero**. Players who are out turn gray, with a line through the name.
- 🙋 Shows **your own MMR** too, in blue: the exact number from the game, also below 8000.
- 🪟 A small **draggable, resizable** overlay that remembers its position and zoom.
- 📈 **Recent form**: each opponent's rating change over the last 7 days (▲ up, ▼ down, – flat).
- 👀 **Preview** your region's current **top 8** anytime — no game needed.
- 🚀 **Auto-start with Hearthstone**: appears when you play, quits when you stop.
- 🎬 **Record your last match** (optional): a small video with a checkpoint at each turn and at
  each Timewarped Tavern, to review your game.
- 🤝 **Standalone** — runs next to HSTracker (or any tracker, or on its own).
- ⚙️ Works in **Solo & Duos**; pick your region, or set a custom Hearthstone path.

## Requirements
- Apple Silicon Mac.
- Hearthstone running **natively (arm64)** — not under Rosetta.
- Region **NA / EU / AP / CN**. The CN leaderboard lookup works, but nobody has tested BGMMR
  with the CN (NetEase) game client yet. If you play on CN, please open an issue with your result.

## Install

**One line (recommended):**
```bash
curl -fsSL -m 20 --retry 5 https://raw.githubusercontent.com/davidyht/BGMMR/main/install.sh | bash
```
Downloads the latest release, closes BGMMR if it runs, installs to `/Applications`, clears the Gatekeeper quarantine,
and launches it.

**Or manually:** download `BGMMR.dmg` from the [Releases](../../releases) page → drag **BGMMR**
to **Applications** → double-click **"First Run - read me.command"** once (needed because the
app isn't notarized).

## Update
BGMMR looks for a new release on GitHub when it starts and once a day. If there is one, the menu-bar
item shows **MMR ↑**. Choose **Update to …** in its menu: BGMMR downloads the release, compares it with
the checksum on GitHub, replaces itself and restarts.

Version 0.1.0 does not have this function. To update from 0.1.0, run the install command again.

## Use
BGMMR lives in the **menu bar** (a small **"MMR"** item near the clock) — no Dock icon.

1. On first launch: accept the disclaimer. BGMMR selects your **region** automatically from
   Hearthstone's log, and starts and quits together with the game. You can change both there.
2. Click **MMR → Show panel preview** to see the panel (your region's current top 8). Drag it
   where you like; drag a corner (or **Zoom In/Out**) to scale it; the **✕** (shown when you
   point at the panel) closes it.
3. Launch Hearthstone (arm64) and play **Battlegrounds** — opponents' MMRs appear in the panel.
   The order follows the game and changes after each fight. In Duos, both players of a team share one place.
   `<8000` means a player isn't on the public leaderboard. CN lists only its top 500 players,
   so there the number is the rating of the last listed player (for example `<13370`).

**Recent form** needs history, and no public API offers it. BGMMR saves the leaderboard ratings
on your Mac each time it loads them, about every 15 minutes while you play. To record them also
when you do not play, turn on **MMR → Update ratings hourly in background**. This runs for a few
seconds each hour while your Mac is awake. Turn it off before you delete the app. A player
without enough history shows `new`. The arrows fill in as you play more. Unlisted players, and players
who share a name with another ranked player, show nothing.

### Record the last match
Turn on **MMR → Record the last match as video**, and allow screen recording for BGMMR when macOS
asks. From then on, BGMMR records each match by itself and keeps only the last one. After a match,
choose **MMR → Watch the last match**. Each turn has a small mark under the video, and each Timewarped
Tavern has a large one. Click a mark, or use ↑ ↓ for turns and 1 or 2 for the Timewarped Taverns.

The video shows only the Hearthstone window, without sound, 1280 pixels wide at 10 frames per second.
It takes about 110 MB for 30 minutes and stays on your Mac, in `~/Movies/BG last match`. To keep a
match, copy the video before the next match ends. If BGMMR restarts during a match, the video before
that stays beside it as `last-match-part-1.mp4`.

This needs macOS 13 and Hearthstone's game log, which HSTracker also uses. If the log is off, BGMMR
offers to turn it on. After an update of BGMMR, macOS needs the permission again, and BGMMR asks for it
when it starts. Until you allow it, the menu bar shows **MMR ⚠**.

Menu options: **Region**, **Show yourself in the list**, **Auto-start with
Hearthstone** (launches BGMMR when the game starts and quits when it closes), **Update ratings
hourly in background** (keeps the rating history current when you do not play), and
**Set Hearthstone path…** (only if auto-detect fails).

## If no ratings appear
If the menu-bar item shows **MMR ⚠**, BGMMR cannot read the game, and the panel and the menu say why.
After a Hearthstone patch, this can mean that BGMMR needs an update: look for one in the menu. If
there is none, please open an issue. If everyone shows `<8000`, make sure that **Region** is correct.

## How it works
Opponent names, your own name and your own MMR come from Hearthstone (read from memory via a bundled
Frida helper); opponents' MMRs come from the public leaderboard APIs of Blizzard and NetEase (CN). The two
are matched by name. Rating history stays in `~/Library/Application Support/BGMMR/history`.

## Build from source
```bash
./setup.sh     # downloads the pinned Frida devkit
./build.sh     # builds BGMMR.app (ad-hoc signed) → build/BGMMR.app
./package.sh   # optional: makes dist/BGMMR.dmg and dist/BGMMR.zip
```

## Roadmap
- [x] 🎉 Initial launch — opponent MMR on NA / EU / AP
- [x] 🇨🇳 CN (NetEase) server support — leaderboard done, not yet tested on a CN game client
- [x] 📈 Opponent trend — show each opponent's recent form (are they winning or losing lately?)
- [ ] ✨ … to be continued

Ideas and PRs welcome!

## License / credits
MIT (see `LICENSE`). Uses [Frida](https://frida.re) (wxWindows licence); inspired by the
Windows [HDT_BGrank](https://github.com/IBM5100o/HDT_BGrank) plugin. See `THIRD-PARTY-NOTICES.md`.

## Disclaimer
BGMMR reads Hearthstone's memory via code injection (Frida). This is a gray area under
Blizzard's Terms of Service and carries a real risk of **anti-cheat action on your account**.
It is **not** affiliated with or endorsed by Blizzard. **Use at your own risk.**
