# Changelog

## 2.0.0

- Home: the island is no longer only about music. Everything that is active now - music, timer - is on one page together with the time, date and battery.
- Pages: icons beside the notch switch between home, music, timer and settings, and so does a two-finger swipe to the side. The island opens on what matters now: playing music first, then a running timer, otherwise home.
- Focus timer: focus and break with your own lengths, a ring with the minutes left beside the notch, and a sound when time is up. The cup button keeps the Mac awake.
- Battery notices: the island shows the charge when you connect the charger and warns at 20% and 10%.
- Lyrics under the closed island: choose "Always" for lyrics in settings and the current line stays under the notch while music plays. Long lines are split and follow the song. The line never blocks clicks and hides when the music is paused. In this mode the online lyrics service gets the title, artist and length of every song you play.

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
