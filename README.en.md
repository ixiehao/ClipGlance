# NextFramePlayer

**Browse fast, land on the exact frame.** A native macOS player built on AVFoundation: a decoded filmstrip under the timeline, trackpad scrubbing that keeps up, and seeking that stops on the frame you clicked. The same player ships as **NextFramePlayerKit**, a Swift package you can embed in your own Mac app.

[Website](https://ixiehao.github.io/NextFramePlayer/) · [简体中文](README.md) · [日本語](README.ja.md) · [Source](https://github.com/ixiehao/NextFramePlayer) · [Report an issue](https://github.com/ixiehao/NextFramePlayer/issues/new/choose)

<img src="website/assets/player-full.webp" width="880" alt="NextFramePlayer main window: a paused video above a filmstrip of ten thumbnails, with the playlist sidebar and volume controls">

## Download

Public beta **0.1.0 (15)**. Requires macOS 13.0 or later. Pick the disk image for your Mac, open it, drag the app to Applications.

| Chip | Package | Size | Signing | Verification |
| --- | --- | --- | --- | --- |
| Apple silicon (arm64) | [NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256) | 1.1 MB | ad-hoc, not notarized | Installed from this DMG, launched and played on Apple silicon |
| Intel (x86_64) | [NextFramePlayer-0.1.0-Mac-Intel.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-Intel.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0-beta.1/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256) | 1.2 MB | ad-hoc, not notarized | **Cross-compiled, signed and structurally verified only — never run on Intel hardware** |

The earlier ZIPs and `SHA256SUMS.txt` remain on the [v0.1.0-beta.1 release page](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.1.0-beta.1).

### Install

1. Open the downloaded DMG and drag **NextFramePlayer** onto the Applications folder shortcut.
2. Launch it from Applications. The build is ad-hoc signed and not notarized, so macOS may block the first launch.
3. If it does: open System Settings → Privacy & Security, choose *Open Anyway*, then confirm.
4. Open a video with ⌘O, or drop one onto the window. The filmstrip appears under the timeline.

Check the download (optional):

```sh
shasum -a 256 NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg   # matches the .dmg.sha256 file
```

## Features

**Filmstrip preview and seeking**
- A decoded filmstrip under the timeline whose cell count follows the window width, from 6 to 16 cells (roughly one per 82 points). Whole-clip, 10-second and 30-second ranges; the playhead area decodes first, the rest arrive in batches.
- Hover for an independent frame preview, click to land on that cell's real sample time, drag to browse continuously. Option fine-tunes and suppresses the inertia tail.
- After 20 seconds idle while paused, only the off-screen thumbnails are released — the strip you can see stays intact, with no blank cells and no re-decoding flash. Hiding the app or closing the player cancels decoding in flight, clears the cache and returns free pages; showing it again rebuilds the same strip.

**Positioning and playback**
- ⌘J opens a jump field that takes `6.5`, `00:00:06.500`, or full-width digits from a Chinese IME. J / L move five seconds; the Left and Right arrow keys step one frame (⇧ steps five, ⌥ jumps to the start or end); the Up and Down arrow keys change the volume in 5% steps.
- Trackpad and wheel feel lives in `TimelineWheelTuning`: the picture follows input at 16 ms, the seek commits within 80 ms of lift-off while keeping the inertia tail, and axis lock needs 3 points of travel so a diagonal gesture is not stolen by the first axis to arrive.
- Four end-of-clip modes: stop, play through the queue, loop one file, loop the list. Only a real end of playback advances the queue — dragging to the end or stepping to the last frame does not.

**Subtitles, audio and picture**
- Embedded subtitle tracks, or SRT, WebVTT and ASS/SSA files with ±0.1 s sync offset; a matching file next to the video is picked up automatically.
- The Audio menu switches native audio tracks; system picture-in-picture shares one playback session with the main window.
- Rotate 90° left or right and the picture, window fitting, thumbnails and hover previews follow. The source file is untouched.
- Save or copy the confirmed frame as a full-resolution PNG, with display rotation applied and no subtitles or window controls.

**A–B range loop**
- Mark A and B on the timeline to re-watch one moment; seeking outside the range pauses the loop but keeps the marks, and clearing them restores normal end-of-clip behaviour. Real-media probe results are in [TESTING](docs/TESTING.md).

**Window, info and privacy**
- Ordinary windows fit the video's display aspect ratio and re-fit after a file change, including portrait and rotated files. Window stays on top, actual size, 50% and fit-to-screen are in the View menu.
- ⌘I opens a video info panel: container, duration, file size, coded and display resolution, aspect ratio, frame rate and audio details, copyable as plain text.
- History is off by default; turning it off clears recent videos and resume positions immediately. No account, no telemetry, no network requests.

## NextFramePlayerKit: embed the player in your app

The player in this app *is* the `NextFramePlayerKit` Swift package, not a separate SDK built alongside it. Add one dependency and your Mac app gets the video surface, filmstrip, gestures, subtitles, audio tracks and picture-in-picture — while your menus, queue and data model stay yours.

- **One product, no outside dependencies.** No FFmpeg, no helper process, no runtime download. The only bundled dependency is the MediaPlayback source snapshot in this repository; icons are a Tabler Icons subset. Both MIT.
- **Small footprint.** Two thumbnail generators at most, a 24 MiB cache budget, three idle-release levels; hiding the player or closing its window cancels in-flight decoding, clears the cache and returns free pages to the system.
- **Your app keeps control.** Window, menus, shortcuts, language and storage belong to the host; the kit exposes sessions, markers, capture and A–B ranges through stable APIs.
- **Pinned versions.** A host locks an exact commit, so updating the kit never silently changes an app that already embeds it.

```swift
// Package.swift
.package(url: "https://github.com/ixiehao/NextFramePlayer.git",
         revision: "9ab121ebb17436205b4ce6faa9e184a7dc0e9654")

// Host target dependencies
.product(name: "NextFramePlayerKit", package: "NextFramePlayer")
```

```swift
// SwiftUI host
PlayerView(session: session, markers: markers, language: .english)
    .task(id: video) { session.open(video, at: startTime) }
    .onDisappear { session.close() }
```

The pinned `9ab121e` is the commit behind tag **Kit-v0.2.1**. Full integration steps, host lifecycle and the upgrade process are in [Player components and integration](docs/README.md) and the [kit integration and upgrade rules](docs/Kit接入与更新规范.md); `bash Scripts/kit-status.sh` cross-checks the source against every host lock.

### Apps integrated so far (integration branch, verified; not yet in a public release)

ShotMap, VideoLocator and MP4Flow each embed the same player on their integration branch (`codex/nextframeplayer-integration`) and have passed acceptance in their own workflows. **Their current public releases (ShotMap v0.2.27, MP4Flow v1.6.1, VideoLocator v0.4.0) do not contain NextFramePlayerKit yet**; it will ship with a future release of each host. The screenshots below come from the integrated builds:

| | ShotMap | Video Locator | MP4Flow |
| --- | --- | --- | --- |
| Screenshot | <img src="website/assets/hosts/shotmap-en.webp" width="230" alt="ShotMap workspace with a video storyboard grid"> | <img src="website/assets/hosts/videolocator.webp" width="230" alt="Video Locator library window listing local video files"> | <img src="website/assets/hosts/mp4flow.webp" width="230" alt="MP4Flow conversion queue with trimming preview"> |
| What it does | Video storyboards and frame sheets, with the player inside the review workspace | Searches local footage by description, opens results in the shared filmstrip and tags them back | MP4 conversion and light editing, using the player for trim preview and frame checks |
| Link | [github.com/ixiehao/ShotMap](https://github.com/ixiehao/ShotMap) | [github.com/ixiehao/VideoLocator](https://github.com/ixiehao/VideoLocator) | [github.com/ixiehao/MP4Flow](https://github.com/ixiehao/MP4Flow) |

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Open a video | ⌘O |
| Play / pause | Space |
| Back / forward one frame | ← / → |
| Five frames back / forward | ⇧← / ⇧→ |
| Five seconds back / forward | J / L |
| Jump to start / end | ⌥← / ⌥→ |
| Jump to time | ⌘J |
| Previous / next video | ⌘[ / ⌘] |
| Save / copy the confirmed frame | ⇧⌘S / ⌥⌘C |
| Rotate clockwise / counter-clockwise | ⌥⌘R / ⇧⌥⌘R |
| Sidebar / filmstrip / playlist | ⌥⌘S / ⌥⌘F / ⌥⌘L |
| Video info | ⌘I |
| Volume ±5% / mute | ↑ / ↓ · M |
| Full screen | ⌃⌘F |
| Actual size / 50% / fit to screen | ⌘1 / ⌘2 / ⌘3 |
| Settings | ⌘, |

## Requirements and known limits

- **System**: macOS 13.0 or later, Apple silicon or Intel.
- **Formats**: whatever AVFoundation decodes. Verified with synthetic H.264, HEVC, VFR, long-GOP and 4K H.264 fixtures — see the [compatibility matrix](docs/TESTING.md).
- **App languages**: English and Simplified Chinese, switchable at runtime; the website also has a Japanese page.
- **Signing**: ad-hoc (`codesign --sign -`), not Apple-notarized, so the first launch needs one Gatekeeper confirmation.
- **Intel**: the `x86_64` build is cross-compiled, signed and structurally verified, but has never been run on Intel hardware. Decoding, window fitting and trackpad feel are unverified.
- **Untested**: HDR, 10-bit and Dolby Vision sources; complex ASS/SSA typesetting plays as styled text without per-glyph positioning.
- **What it writes**: besides the app bundle, only this app's preferences and — if you enable history — recent videos and resume positions. When you explicitly save the current frame (⇧⌘S), the app writes the PNG to the location you pick in the save panel and refuses to overwrite the source video.

## Feedback

If a frame behaves oddly, report it with the macOS version, the Mac model and the file type in [Issues](https://github.com/ixiehao/NextFramePlayer/issues/new/choose). Test notes and the compatibility matrix are in [TESTING](docs/TESTING.md).

## Build from source

Verified with Xcode 27.2 and Swift 6.4.2; the manifest is Swift tools 5.9. No external SwiftPM dependencies.

```sh
bash Scripts/build-app.sh arm64     # local prototype .app into dist/arm64/
bash Scripts/package-dmg.sh         # drag-to-install DMG into dist/
swift test --disable-sandbox        # run Scripts/make-fixtures.sh first for synthetic media
```

Packaging details, fixture scripts and the full verification command list are in the [development docs](docs/README.md); DMG packaging and what is (and is not) byte-reproducible are covered in [installer build](docs/INSTALLER-BUILD.md).

## License

[MIT](LICENSE). Third-party components and icon licenses are listed in [NOTICE](NOTICE.md): MediaPlayback (MIT) and Tabler Icons Outline v3.57.0 (MIT). All three license texts ship inside the app bundle and are readable offline under *About NextFramePlayer → Licenses*.
