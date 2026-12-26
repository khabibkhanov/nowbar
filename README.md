<p align="center"><img src="site/img/icon.png" width="96" alt="NowBar icon"></p>

<h1 align="center">NowBar</h1>

<p align="center">A free, open-source Dynamic Island for the MacBook notch that shows what's playing - Spotify, Apple Music, Yandex Music, YouTube in the browser and more. A lightweight NotchNook / Boring Notch alternative focused on music.</p>

<p align="center">
  <a href="https://nowbar.renth.uz"><b>Download</b></a> ·
  <a href="https://github.com/khabibkhanov/nowbar/releases">Releases</a> ·
  <a href="LICENSE">MIT License</a>
</p>

<p align="center">
  <a href="https://github.com/khabibkhanov/nowbar/releases/latest"><img src="https://img.shields.io/github/v/release/khabibkhanov/nowbar?label=version" alt="Latest version"></a>
  <a href="https://github.com/khabibkhanov/nowbar/releases"><img src="https://img.shields.io/endpoint?url=https%3A%2F%2Fnowbar.renth.uz%2Fapi%2Fbadge" alt="Installs"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/khabibkhanov/nowbar" alt="MIT License"></a>
</p>

<p align="center"><img src="site/img/island-expanded.png" width="560" alt="NowBar expanded"></p>

## Features

- Lives around the notch: album art and a live equalizer when collapsed, full controls when you hover.
- Works with any app that reports "Now Playing" to macOS.
- Synced lyrics under the player, and a line under the closed notch if you like, from [LRCLIB](https://lrclib.net). Off by default.
- A home page with the time, battery and everything that is active now. Switch pages with the icons beside the notch or a two-finger swipe.
- Focus timer, keep-awake switch and battery notices.
- Accent color follows the album art, or the player's own color (Spotify green, YouTube red, ...).
- Starts at login, appears only while something is playing, a timer is running or there is a battery notice.
- Updates itself in the background (Sparkle, EdDSA-signed).
- Sends nothing on its own. The only network traffic is the update check, feedback you choose to send, and lyrics if you turn them on: LRCLIB then gets the title, artist and length of a song while its lyrics are open, or of every song if you keep the line under the notch.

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
| Scope | Music, timer, battery notices | Music, file shelf, HUDs and more | Productivity hub | Live activities, HUDs |

If you want a file shelf, calendar or HUD replacements, the others are a better fit.
If you just want to see and control your music around the notch, with no setup, NowBar is for you.
It runs on macOS 14+ on both Apple Silicon and Intel, idles at about 0.2% CPU, and installs without Terminal.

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
| `Settings.swift`, `Welcome.swift`, `Feedback.swift` | Settings page, first-run window, feedback form |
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

NowBar - Mac notch'i atrofida hozir qo'yilgan musiqani ko'rsatadigan Dynamic Island.
Yuklab olish va o'rnatish yo'riqnomasi: **https://nowbar.renth.uz**.
Xato yoki taklif bo'lsa: island → ⚙ → "Fikr bildirish", yoki shu yerda issue oching.
