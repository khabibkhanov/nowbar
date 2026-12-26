# Changelog

## 2.0.0

NowBar is now a full Dynamic Island for the notch: music is one part of it. Music, the timer, battery notices and connected devices are on by default. Everything else, such as the lock screen player, calendar, weather, notes, clipboard history and AI agents, is optional: switch each one on or off in settings.

- Home: the time, a greeting, the date, battery and everything that is active now on one page.
- Pages: icons beside the notch or a two-finger swipe to the side switch between them. The island opens on what matters now: something waiting for you first, then a running timer or the music. The open island is wider.
- Settings window: all options in one place. Open it from the island's settings page or by opening NowBar again. Drag pages into the order you like.
- AI agents: see when Claude Code, Codex, Antigravity, Gemini CLI, OpenCode, Cursor, Copilot CLI, Qwen Code, Devin or Amp is working or done, and answer Claude Code, Codex, OpenCode, Qwen Code and Devin permission requests from the notch. Only the ones installed on your Mac are listed. Copilot CLI, Qwen Code, Devin and Amp were built from their official documentation and not yet tried in a real session: if one misbehaves, turn it off on the agents page and tell us.
- AI usage limits: how much of the Claude Code and Codex limits is used and when they reset, with a warning at 90%. Claude's number covers the terminal and the Claude app.
- Keyboard shortcut: Control-Option-Command-N opens NowBar from anywhere, arrows switch pages, Esc closes. Change it, pick a page or turn it off in settings.
- First-run window: choose the features you need. If you update from 1.x it is offered once and keeps your settings.
- Lock screen player: artwork, progress, controls and, if lyrics are on, the current line while the Mac is locked.
- Lyrics under the closed island: choose "Always" for lyrics in settings. In this mode the online lyrics service gets the title, artist and length of every song you play.
- Focus timer: focus and break with your own lengths, and a sound when time is up. The cup button keeps the Mac awake.
- File shelf: drag files to the notch, then drag them out anywhere or send them with AirDrop.
- Calendar: today's and tomorrow's events, a countdown before the next one and a Join button for Zoom, Meet and Teams.
- Notes and to-dos: type a line, press Enter, tick it off. Stored only on your Mac.
- Clipboard history: the last 50 texts, links, images and files, one click to copy again. Kept in memory only; entries marked as passwords are skipped.
- Weather for a city you choose, without location access.
- System page: CPU, memory, free disk space and network speed, measured only while the page is open.
- Menu bar pins: keep the song, the timer or CPU load in the menu bar, always or only when active.
- Battery notices when you connect the charger and at 20% and 10%.
- Connected devices: headphones, speakers, mouse, keyboard, trackpad and game controllers with their name and, where macOS knows it, battery. A notice when one connects or its battery gets low, and a page with everything connected now. No Bluetooth permission needed.
- Macs without a notch get a compact pill, and with several displays you choose where the island lives or let it follow the cursor.

## 1.9.0

- Synced lyrics under the player: the current line and the next one. Turn them on in settings, then show or hide them with the button next to the volume. Lyrics come from an online lyrics service, which gets the title, artist and length of a song only while its lyrics are open. Off by default.
- The playback position is now exact to a fraction of a second (it could be up to a second ahead).

## 1.8.0

- Volume in the island: the 🔊 button turns the progress bar into a volume slider with mute and a sound output menu (speakers, headphones, monitor). When the Mac cannot change the volume of the device (for example HDMI), the device name is shown instead.
- Scroll over the open island with two fingers (or the mouse wheel) to change the volume.
- The volume keys briefly open the island and show the new volume.
- Seek by dragging the progress bar; the time follows the finger and the player jumps once you let go.
- Shuffle and repeat buttons for players that support them (for example Apple Music).

## 1.7.0

- Lower battery use: the cursor is only checked while it moves, so NowBar no longer wakes the CPU when the mouse is still.
- The island hides over full-screen apps (movies, games, presentations) and comes back together with the menu bar. Can be turned off in settings.
- When opened from the disk image or Downloads, NowBar offers to move itself to Applications. From there it can update and start at login.
- Updates no longer install silently: NowBar shows what changed and lets you install now or later.
- The interface is available in Uzbek, Russian and English. It follows the macOS language and can be changed in settings.
- Fixed: after seeking, the progress bar no longer jumps back to the old position for a moment.

## 1.6.0

- New color mode "Ilova rangi": the island takes the player's own color - Spotify green, Apple Music red, YouTube in a browser red, other apps the color of their icon.

## 1.5.0

- NowBar is open source under the MIT License.
- New home: https://nowbar.renth.uz. Downloads and updates are served from GitHub Releases.
- Feedback goes to a private repository.
- License notices for Sparkle and mediaremote-adapter are included in the app.

## 1.4.0

- Automatic updates: new versions download in the background and install while nothing is playing. Can be turned off in settings.

## 1.3.0

- In-app feedback: report a bug, suggest an idea or send any message from the settings.
- More compact island: 360pt wide, smaller cover and controls.
- Unified spacing, corner radii and control sizes.

## 1.2.0

- Settings live inside the island (⚙); the menu bar icon is gone.
- Download as a DMG.

## 1.1.0

- Welcome window on first launch and a new app icon.
- Switching tracks no longer closes and reopens the island.

## 1.0.0

- First release: Dynamic Island around the notch for any player, album colors, automatic updates through Sparkle, universal build.
