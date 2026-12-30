<div align="center">

<img src="assets/icon.png" width="180" alt="StandLock">

# StandLock

**A macOS menu bar app that locks your screen until you stand up.**

[![Version](https://img.shields.io/github/v/release/yagizdo/standlock?label=version&color=blue)](https://github.com/yagizdo/StandLock/releases)
[![Downloads](https://img.shields.io/endpoint?url=https%3A%2F%2Fstandlock.app%2Fapi%2Fbadge%2Fdownloads)](https://github.com/yagizdo/StandLock/releases)
[![Release](https://github.com/yagizdo/standlock/actions/workflows/release.yml/badge.svg)](https://github.com/yagizdo/standlock/actions/workflows/release.yml)
[![macOS 13+](https://img.shields.io/badge/macOS-13%2B-brightgreen)](https://github.com/yagizdo/StandLock/releases/latest)
[![Homebrew](https://img.shields.io/badge/brew-yagizdo%2Ftap%2Fstandlock-orange)](https://github.com/yagizdo/homebrew-tap)
[![License: MIT](https://img.shields.io/badge/license-MIT-purple)](LICENSE)
[![Website](https://img.shields.io/badge/website-standlock.app-blue)](https://standlock.app?ref=github-readme)
[![BuyMeACoffee](https://raw.githubusercontent.com/pachadotdev/buymeacoffee-badges/main/bmc-donate-yellow.svg)](https://buymeacoffee.com/yagizdo)

<img src="assets/break-gentle.png" width="820" alt="StandLock break overlay with a countdown and an exercise suggestion">

</div>

You know you should stand up. You've also dismissed every reminder that told you so.

StandLock doesn't ask. When a break is due, it covers every display with a countdown and an exercise, and you choose beforehand how hard it is to get out of. It's free and open source, written in Swift. There's no account to make and no analytics.

```bash
brew install --cask yagizdo/tap/standlock
```

Or [download the DMG](https://github.com/yagizdo/StandLock/releases/latest) and drag StandLock to Applications. Requires macOS 13 or later. Start on Gentle, where one click gets you out, and get stricter when you're ready.

## Features

### Hard to ignore

| Level | How you get out |
|-------|-----------------|
| Gentle | Click skip |
| Firm | Wait, then type a phrase |
| Strict | Input is blocked. Hold Ctrl+Option+Command to exit |

- Set a level per schedule and change it anytime
- Turn on escalation and each skip makes the next break harder: a button that runs from your cursor, mini-games, sentences you'd rather not type
- Complete a break and escalation resets
- Daily skip limits for Gentle and Firm, or no limit for Gentle

<p align="center">
  <img src="assets/break-firm.png" height="230" alt="Firm break screen asking you to type a phrase to dismiss">
  <img src="assets/escalation.gif" height="230" alt="The skip button moving away from the cursor">
</p>

### Fits your day

- Several schedules, each with its own days, hours and level
- Templates for 20-20-20, Pomodoro and 52/17
- Alternating intervals, like 58 minutes sitting and 28 standing
- Every break of the day listed before you save
- Breaks wait for meetings, screen recordings, screen sharing and calendar events
- If you were already away from your desk, the break counts as done
- If you walk away during a break and miss its end, the next countdown can wait until you're back
- You can postpone a break once when a call comes up
- Start a Pomodoro session from the menu bar: 25 min focus, 5 min breaks, a 15 min long break after four rounds, all adjustable in Settings › Pomodoro. It can cover the screen during focus instead, for work away from the Mac
- Pomodoro can start by itself at your first key press of the day, and show a 20-second eye break every 20 minutes of focus
- Each schedule can show a 20-second eye break every 20 minutes between its breaks

<p align="center"><img src="assets/schedules.png" width="460" alt="Schedule form with days, hours, alternating intervals and the day's break times"></p>

### A scene in your menu bar

- Pick one of 20 scenes, from an hourglass or a calico cat to a capybara in a hot spring, or turn it off
- The scene changes with your break: alert in the last minute, resting when you pause
- Countdown, today's stats, Pomodoro, Break now, Skip and Pause in one panel
- The menu bar icon fills up as your next break gets closer. It also shows when breaks are paused, when one is waiting, and when you have no schedules

<p align="center"><img src="assets/scenes.webp" width="640" alt="The hourglass, penguin, calico cat and desk scenes, animated"></p>

<p align="center"><img src="assets/menubar.png" width="760" alt="Four menu bar panels, each in a different break state"></p>

### Streaks, colours and the rest

- Completions, skips, Pomodoro rounds, streaks and a year heatmap, plus a timeline of your day, a weekly comparison and the hours when you skip breaks
- Your own break screen colours and message
- One of your pictures behind the timer, the same one every break or a different one each time
- Pauses your media during a break, with optional sounds before, at the start and after. The sounds can play on your Mac's speakers even when you wear headphones
- Lock your Mac when a break ends if you walked away during it
- System, Light or Dark, in English, Turkish or Simplified Chinese
- Launch at login, and updates through Sparkle (automatic checks off by default) or Homebrew (hourly check, one click). After an update, the panel tells you what's new
- Export your settings and schedules to a file and import them on another Mac, or reset StandLock to start over
- A Troubleshooting page in Settings for when breaks stop coming or a break will not close
- A diagnostic report you can read, copy or save when something goes wrong. It leaves out names, texts you typed and file paths, and StandLock never sends it

<p align="center">
  <img src="assets/statistics.png" height="330" alt="Statistics page with six metric cards and a year heatmap">
  <img src="assets/settings-break-screen.png" height="330" alt="Break Screen settings with a live preview, custom colours and your own pictures">
</p>

<div align="center">

**[Download StandLock](https://github.com/yagizdo/StandLock/releases/latest)**

</div>

## Local integrations

Scripts and tools on your Mac can follow StandLock, for example to turn a keyboard light red during a break. Turn on **Share Status with Other Apps** in Settings > Integrations. It is off by default. The [integration guide](https://standlock.app/integrations) has examples for Shortcuts and Terminal scripts.

While it is on, StandLock writes its state to `~/Library/Application Support/StandLock/state.json` each time the state changes, and never in between. Only your user account can read the file. After each write, and when the file is deleted, StandLock posts the distributed notification `com.yagizdokumaci.standlock.stateChanged` with no payload. Read the file when it arrives, or watch the folder. Every write replaces the whole file at once, so you never read half of it. The file only reports: editing it changes nothing in StandLock.

```json
{
  "interval": { "count": 2, "index": 1, "label": "Standing" },
  "lastBreak": { "endedAt": "2026-12-20T11:58:10Z", "outcome": "skipped" },
  "pid": 4821,
  "schemaVersion": 1,
  "source": "schedule",
  "state": "working",
  "until": "2026-12-20T12:45:00Z",
  "updatedAt": "2026-12-20T12:00:00Z"
}
```

| Key | Value |
|-----|-------|
| `schemaVersion` | `1` |
| `updatedAt` | When StandLock wrote the file, ISO 8601 in UTC |
| `pid` | StandLock's process ID |
| `state` | `working`, `break` (20-second eye breaks too), `paused`, `postponed` (you asked for a few more minutes), `deferred` (waiting for a call, a meeting or screen sharing to end), `waiting` (a break ended while you were away; the next interval starts when you are back) or `inactive` (no break left today, or no schedule on) |
| `until` | When the state is due to change: the next break while `working`, the end of the break or the pause, or the next break when it is on a later day. `null` when there is no such time |
| `source` | `pomodoro` during a Pomodoro session, otherwise `schedule`. A session reports work or rest, so a focus phase reads `working` even when StandLock covers the screen for it |
| `interval` | The block of a schedule's interval cycle: `label` (your text, or `null`), `index` (from 0) and `count`. During a break it is the block that comes next. `null` when no block is running right now, as while postponed, paused or waiting, during a Pomodoro session, or for a schedule without a cycle |
| `lastBreak` | How the last break since StandLock started ended: `outcome` (`completed`, `skipped`, `escaped` through the emergency exit, or `interrupted` by a lock or sleep) and `endedAt`. `null` until a break ends. Eye breaks are not counted |

Every key is always present. A key without a value is `null`.

StandLock deletes the file when it quits and when you turn the setting off. If StandLock crashes, the file stays behind, so check that `pid` is still running: `kill -0 <pid>` exits with 0 only if it is. A later version can add keys without changing `schemaVersion`; a renamed key or a changed meaning gets a new number. If `schemaVersion` is not `1`, do not act on the file. Treat a `state` you do not know as `inactive`.

To read the state from a shell:

```sh
plutil -extract state raw -o - ~/Library/Application\ Support/StandLock/state.json
```

A Debug build from source uses `~/Library/Application Support/com.yagizdokumaci.standlock.debug/state.json` and `com.yagizdokumaci.standlock.debug.stateChanged`.

## Permissions

StandLock asks only when you use a feature that needs a permission. If you revoke one, Strict schedules run as Firm and calendar integration is skipped until you grant it again.

| Permission | Used for |
|------------|----------|
| Accessibility | Strict mode: blocks keyboard and mouse during breaks |
| Input Monitoring | Strict mode: the emergency key combo |
| Calendar | Optional: reads events to defer breaks, never changes them |

StandLock does not open your camera or microphone. It only checks whether another app is using them.

## Build from source

```bash
git clone https://github.com/yagizdo/StandLock.git
cd StandLock
open StandLock.xcodeproj
```

Build and run the `StandLock` scheme.

## Contributing

Bug fix: open a PR. Feature or behaviour change: open an issue first. Setup, tests and PR expectations are in [CONTRIBUTING.md](CONTRIBUTING.md).

## License

MIT · Yilmaz Yagiz Dokumaci ([yagizdo](https://x.com/yagizdo))
