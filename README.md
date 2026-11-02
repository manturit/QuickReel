# QuickReel

A native macOS screen recorder in the spirit of Loom: your screen, your webcam in a
floating circle, your microphone and your computer's sound — saved as an
upload-ready MP4.

## Features

- **Screen + camera bubble** — the round webcam bubble floats above everything and is
  recorded exactly where you place it. Hover it for size (S/M/L), mirror and hide.
  Drag it anywhere.
- **Mic + system audio** — both captured by ScreenCaptureKit on one clock and mixed
  into a single AAC track (upload sites only play the first track, so separate tracks
  would lose your voice).
- **Quick Record** (on by default) — the MP4 is written straight into your recordings
  folder *while* you record, in 2-second fragments. Stopping only closes the file
  (≈0.1 s, regardless of length) — there's no export or render step. Even if the app
  or your Mac crashes mid-recording, everything up to the last couple of seconds is
  a playable file.
- **Standard mode** — Quick Record off: after you stop, a review window lets you trim
  (QuickTime-style handles) before saving. Trims are passthrough, no re-encode.
- Pause / resume, restart, discard (to Trash), 3-second countdown, click highlighting,
  720p / 1080p / 1440p / Native at 30 or 60 fps (H.264; HEVC only above 4K).
- Your QuickReel windows (main panel, recording controls, countdown, bubble controls)
  never appear in the video.
- Menu-bar timer and global shortcuts: **⌥⇧R** start/stop, **⌥⇧P** pause/resume.
- Upload helpers: drag a recording from the "Saved" popup or the Recent list straight
  into a browser upload page, or use **Copy File** and paste into Slack/Mail/Drive.

Recordings go to `~/Movies/QuickReel` (changeable in the panel).

## Build & run

Requires macOS 15+ and the Xcode Command Line Tools (Swift 6).

```bash
./scripts/build.sh          # builds and signs build/QuickReel.app
open build/QuickReel.app
```

On first launch macOS asks for Camera, Microphone and Screen Recording access. For
Screen Recording, turn QuickReel on in *System Settings › Privacy & Security › Screen &
System Audio Recording*, then relaunch. If macOS asks whether QuickReel may "bypass the
system private window picker", choose **Allow**.

The build script signs with a self-signed certificate kept in
`build/signing.keychain-db` (project-local, never added to your login keychain), so the
permissions you grant survive rebuilds. To keep using it day-to-day, drag
`build/QuickReel.app` into `/Applications`.

## Tests

```bash
.build/release/SelfTest
```

Headless checks of the recording pipeline with synthetic screen frames and audio:
output sizing, the audio mixer (two formats, jittered timestamps, no clicks), the
fragmented writer (static screen, pause/resume, A/V sync, ffmpeg-clean output),
stop time for long recordings, passthrough trimming, and crash safety (the writer is
`kill -9`'d mid-recording and the file must still play).

The app also has a scripted end-to-end mode that drives a real recording through the
UI controller and writes a JSON report:

```bash
open build/QuickReel.app --args --autotest seconds=10 quick=1 pauseAt=4 pauseFor=2 \
  hideCameraAt=6.5 showCameraAt=8 report=/tmp/quickreel-e2e.json
```

Options: `seconds`, `quick` (0/1), `pauseAt`, `pauseFor`, `hideCameraAt`,
`showCameraAt`, `crashAt` (SIGKILL mid-recording), `trim` (standard mode), `fps`,
`resolution` (`p720`/`p1080`/`p1440`/`native`), `report`, `quit`.

To check the UI in a specific appearance without changing System Settings:
`open build/QuickReel.app --args -QRAppearance dark` (or `light`).

Logs: `~/Library/Logs/QuickReel.log`.

## Design

UI tokens live in `Sources/QuickReel/Theme.swift`: a teal brand palette (from the
ui-ux-pro-max "Minimalism & Swiss" system for productivity tools), semantic colors for
light and dark mode with every text pair at WCAG AA (≥ 4.5:1), a 4/8 pt spacing scale,
a 12/13/15/17 pt type scale, and motion that honors Reduce Motion. Every icon-only
control has a VoiceOver label.

## Layout

```
Sources/QuickReelCore/   capture + encoding engine (ScreenRecorder, MovieWriter, AudioMixer)
Sources/QuickReel/       the app (panel, camera bubble, HUD, review window, menu bar)
Sources/SelfTest/        pipeline self-tests
scripts/build.sh         build, bundle, icon, sign
```
