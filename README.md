<p align="center"><img src="site/img/icon.png" width="96" alt="NowBar icon"></p>

<h1 align="center">NowBar</h1>

<p align="center">A free, open-source Dynamic Island for the MacBook notch. It shows what's playing - Spotify, Apple Music, Yandex Music, YouTube in the browser and more - and adds a timer, AI agents, a file shelf, a calendar and other tools you can turn on. A NotchNook / Boring Notch alternative.</p>

<p align="center">
  <a href="https://nowbar.renth.uz"><b>Download</b></a> ·
  <a href="https://github.com/khabibkhanov/nowbar/releases">Releases</a> ·
  <a href="LICENSE">MIT License</a>
</p>

<p align="center">
  <a href="https://github.com/khabibkhanov/nowbar/releases/latest"><img src="https://img.shields.io/github/v/release/khabibkhanov/nowbar?label=version" alt="Latest version"></a>
  <a href="https://github.com/khabibkhanov/nowbar/releases"><img src="https://img.shields.io/github/downloads/khabibkhanov/nowbar/NowBar.dmg?label=downloads&color=brightgreen&displayAssetName=false" alt="Downloads"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/khabibkhanov/nowbar" alt="MIT License"></a>
</p>

<p align="center"><img src="site/img/island-expanded.png" width="560" alt="NowBar expanded"></p>

## Features

- Lives around the notch: album art and a live equalizer when collapsed, full controls when you hover.
- Works with any app that reports "Now Playing" to macOS.
- Synced lyrics under the player, and a line under the closed notch if you like, from [LRCLIB](https://lrclib.net). Off by default.
- A home page with the time, battery and everything that is active now. Switch pages with the icons beside the notch or a two-finger swipe.
- Focus timer, keep-awake switch, battery notices. Connected devices (headphones, mouse, keyboard, game controllers) with their battery, without the Bluetooth permission.
- AI agents (optional): see when Claude Code, Codex, Antigravity, Gemini CLI, OpenCode, Cursor, Copilot CLI, Qwen Code, Devin or Amp is working or done, and answer Claude Code, Codex, OpenCode, Qwen Code and Devin permission requests from the notch. Only the ones installed on your Mac are listed. Shows how much of the Claude Code and Codex usage limits is used: NowBar asks Claude Code's own `/usage` command and reads Codex session files, never your login. Turning a tool on adds a NowBar hook to its settings; turning it off removes it.
- A global keyboard shortcut (Control-Option-Command-N, changeable) that needs no Accessibility permission.
- Lock screen player (optional): control music without unlocking. Uses private macOS APIs and hides itself where they are unavailable.
- File shelf with AirDrop, calendar with one-click join, notes and to-dos, clipboard history, weather, system stats: each one optional, off by default.
- Menu bar pins for the song, timer or CPU load.
- Works on Macs without a notch and with several displays.
- All settings in their own window; drag pages into your order.
- Accent color follows the album art, or the player's own color (Spotify green, YouTube red, ...).
- Starts at login, appears only while something is playing, a timer is running or there is a battery notice.
- Updates itself in the background (Sparkle, EdDSA-signed).
- Sends nothing on its own. The only network traffic is the update check, feedback you choose to send, weather if you turn it on ([Open-Meteo](https://open-meteo.com/), CC BY 4.0, gets the city you type; city search uses GeoNames), and lyrics if you turn them on: LRCLIB then gets the title, artist and length of a song while its lyrics are shown, or of every song if you keep the line under the notch.

Requires macOS 14 or later, Apple Silicon or Intel.

## Install

Download the DMG from **[nowbar.renth.uz](https://nowbar.renth.uz/en/)**, or with Homebrew:

```sh
brew tap khabibkhanov/tap && brew trust --tap khabibkhanov/tap
brew install --cask khabibkhanov/tap/nowbar
```

NowBar is not notarized by Apple yet, so on first launch macOS may block it.
Open **System Settings → Privacy & Security** and click **Open Anyway** at the bottom. You only do this once.

## How it compares

There are many notch apps. NowBar is a Dynamic Island for the notch that starts with music and tries to stay light.

| | NowBar | [The Boring Notch](https://github.com/TheBoredTeam/boring.notch) | NotchNook | Alcove |
|---|---|---|---|---|
| Price | Free | Free | Paid | Paid |
| Open source | Yes (MIT) | Yes | No | No |
| Scope | Music, timer, AI agents, shelf, calendar, notes and more | Music, file shelf, HUDs and more | Productivity hub | Live activities, HUDs |

If you want replacements for the volume and brightness HUDs, the others are a better fit.
More apps, prices and what each does better: [nowbar.renth.uz/en/compare](https://nowbar.renth.uz/en/compare/).
It runs on macOS 14+ on both Apple Silicon and Intel and installs without Terminal.

## Build from source

```sh
./scripts/setup.sh   # once: fetches mediaremote-adapter and Sparkle into vendor/
./build.sh           # builds a universal app, installs to ~/Applications and launches it
```

Only the Xcode command line tools are needed (`swiftc`, `lipo`, `codesign`).

| Path | What |
|---|---|
| `main.swift` | Player, island window and views, app delegate |
| `Modules.swift` | What every extra feature implements: on/off, activity, notices, page |
| `Home.swift` | Home page and the page icons beside the notch |
| `FocusTimer.swift`, `Battery.swift` | Timer, keep awake, battery notices |
| `Lyrics.swift` | LRCLIB lookup, LRC parser and the lyrics view |
| `Agents.swift` | AI agent status and permission requests: one adapter per tool, hooks, local socket |
| `AgentLimits.swift` | Usage limits reported by Claude Code and Codex |
| `Shortcut.swift` | Global keyboard shortcut |
| `Lock.swift`, `Pins.swift`, `Displays.swift` | Lock screen player, menu bar items, displays and the no-notch look |
| `CalendarEvents.swift`, `Clipboard.swift`, `Headphones.swift` with `Devices.swift`, `Notes.swift`, `Shelf.swift`, `Stats.swift`, `Weather.swift` | One optional feature each |
| `SettingsWindow.swift`, `Settings.swift` | Settings window, quick settings in the island |
| `Welcome.swift`, `Feedback.swift` | First-run window, feedback form |
| `Assets.swift`, `scripts/render-assets.sh` | Renders the app icon and website images |
| `site/` | Website, `appcast.xml` |
| `worker/` | Cloudflare Worker for `/api/feedback` |
| `release.sh` | Builds, signs the update, publishes a GitHub Release and the website |

## How it works

macOS 15.4 and later block the private MediaRemote framework for third-party apps.
NowBar uses [mediaremote-adapter](https://github.com/ungive/mediaremote-adapter), which reads it through `/usr/bin/perl`,
and streams now-playing changes as JSON.

## Releasing

Maintainer notes: [RELEASING.md](RELEASING.md).

## Contributing

Issues and pull requests are welcome, see [CONTRIBUTING.md](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md).
What changed in each version: [CHANGELOG.md](CHANGELOG.md).
Security problems: see [SECURITY.md](SECURITY.md).

## License

NowBar is released under the [MIT License](LICENSE).
Bundled third-party software and its licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

---

## O'zbekcha

NowBar - Mac notch'i uchun Dynamic Island: hozir qo'yilgan musiqa, taymer, AI agentlar, fayl javoni, kalendar va boshqalar.
Yuklab olish va o'rnatish yo'riqnomasi: **https://nowbar.renth.uz**.
Xato yoki taklif bo'lsa: island → ⚙ → "Fikr bildirish", yoki shu yerda issue oching.
