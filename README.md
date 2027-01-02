# NextFramePlayer

**Browse fast, land on the exact frame.** A lightweight native macOS player built on AVFoundation: a decoded filmstrip under the timeline, trackpad scrubbing that keeps up, and seeking that stops on the frame you clicked. The locally renamed player is available as **ClipGlanceKit**, a Swift package you can embed in your own Mac app.

[Website](https://ixiehao.github.io/NextFramePlayer/) · [简体中文](docs/i18n/README.zh-Hans.md) · [日本語](docs/i18n/README.ja.md) · [Source](https://github.com/ixiehao/NextFramePlayer) · [Report an issue](https://github.com/ixiehao/NextFramePlayer/issues/new/choose)

<img src="website/assets/player-full.webp" width="880" alt="NextFramePlayer main window: a paused frame of Tears of Steel above a filmstrip of eight thumbnails, with the playlist sidebar and volume controls on the right">

> **Demo footage:** *Tears of Steel* (2012) © Blender Foundation / Blender Institute, licensed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). The screenshot above, the website images and the share cards use this footage.

## Download

Stable release **0.1.0 (16)**. Requires macOS 13.0 or later. Pick the disk image for your Mac, open it, drag the app to Applications.

| Chip | Package | Size | Signing | Verification |
| --- | --- | --- | --- | --- |
| Apple silicon (arm64) | [NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256) | 1.1 MB | ad-hoc, not notarized | Installed from this DMG, launched and played on Apple silicon |
| Intel (x86_64) | [NextFramePlayer-0.1.0-Mac-Intel.dmg](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-Intel.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256) | 1.2 MB | ad-hoc, not notarized | **Cross-compiled, signed and structurally verified only — never run on Intel hardware** |

`SHA256SUMS.txt` is attached to this release; the earlier beta (v0.1.0-beta.1, with its ZIPs) remains on the [v0.1.0-beta.1 release page](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.1.0-beta.1).

### Install

1. Open the DMG and drag **NextFramePlayer** onto the Applications shortcut.
2. Launch from Applications. The build is ad-hoc signed and not notarized, so macOS may block the first launch: open System Settings → Privacy & Security, choose *Open Anyway*, then confirm.
3. Open a video with ⌘O or drop one onto the window.

Verify the download:

```sh
shasum -a 256 -c SHA256SUMS.txt   # or compare with the sidecar .dmg.sha256
```

## Features

- **Filmstrip.** Decoded thumbnails up to 62pt tall, sized proportionally so complete frames fill the strip, over the whole clip, 10 seconds or 30 seconds. Hover for a preview, click the white guide to seek, and drag to browse. Idle cleanup preserves visible thumbnails.
- **Frame-exact navigation.** ← / → step one frame (⇧ steps five, ⌥ jumps to start or end); ⌘J jumps to a timecode (`6.5`, `00:00:06.500` or full-width digits); J / L move five seconds.
- **Playback.** Up / Down change volume in 5% steps, M mutes; four end-of-clip modes (stop, play the queue, loop one file, loop the list).
- **Subtitles and audio.** Embedded tracks or SRT / WebVTT / ASS / SSA files with ±0.1 s sync; switch audio tracks; system picture-in-picture.
- **Picture.** Rotate 90° left or right; save the confirmed frame as full-resolution PNG (⇧⌘S) or copy it (⌥⌘C). The source video is never written.
- **A–B loop.** Mark a range on the timeline and replay it.
- **Info and window.** ⌘I shows container, codecs, coded and display resolution, frame rate and audio tracks. Ordinary windows fit the video's aspect ratio; small windows automatically show only the progress bar. Always on top, actual size, 50% and fit to screen.
- **Private by default.** History is off; no account, no telemetry. The app contacts GitHub only to check for a newer stable release (at launch and from *Help → Check for Updates…*) and opens the release page when you ask — it never downloads an installer itself.
- **Languages.** English, 简体中文, 繁體中文 and 日本語 — follow the system language or switch at runtime.
- **Autoplay on open.** Choose in Settings whether opening a file starts playback or stays paused; paused is the default.

## ClipGlanceKit: embed the player in your app

The player in this app *is* the `ClipGlanceKit` Swift package. Add one dependency and your Mac app gets the video surface, filmstrip, gestures, subtitles, audio tracks and picture-in-picture — your menus, queue and data model stay yours.

- **No outside dependencies.** No FFmpeg, no helper process, no runtime download; only the bundled MediaPlayback snapshot and a Tabler Icons subset (both MIT).
- **Small footprint.** At most two thumbnail generators, a 24 MiB cache budget and three idle-release levels.
- **Your app keeps control.** Window, menus, shortcuts, language and storage belong to the host; the kit exposes sessions, markers, capture and A–B ranges through stable APIs.
- **Pinned versions.** A host locks an exact commit, so updating the kit never silently changes an app that already embeds it.

```swift
// Package.swift
.package(path: "../ClipGlance")

// Host target dependencies
.product(name: "ClipGlanceKit", package: "ClipGlance")
```

```swift
// SwiftUI host
PlayerView(session: session, markers: markers, language: .english)
    .task(id: video) { session.open(video, at: startTime) }
    .onDisappear { session.close() }
```

The example above uses the locally renamed source; no 1.x Kit tag has been published. Existing releases pin **Kit-v0.2.2** (`07faf3a`), which exports the historical `NextFramePlayerKit` product. Integration steps, host lifecycle and upgrades are in [Player components and integration](docs/README.md) and the [Kit integration and upgrade rules](docs/Kit接入与更新规范.md); `bash Scripts/kit-status.sh` cross-checks the source against every host lock.

### Apps that embed the kit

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
| Jump to time | ⌘J |
| Previous / next video | ⌘[ / ⌘] |
| Save / copy the confirmed frame | ⇧⌘S / ⌥⌘C |
| Volume ±5% / mute | ↑ / ↓ · M |
| Settings | ⌘, |

The rest (rotation, panels, full screen, actual size, video info) is in *Help → NextFramePlayer Help*.

## Requirements and known limits

- **System**: macOS 13.0 or later, Apple silicon or Intel.
- **Formats**: whatever AVFoundation decodes — H.264, HEVC tagged `hvc1`, ProRes and MPEG-2 open; MKV, WebM, AVI, WMV, FLV and HEVC tagged `hev1` do not. Measured tables are on the [website](https://ixiehao.github.io/NextFramePlayer/#formats) and in [TESTING](docs/TESTING.md).
- **Signing**: ad-hoc (`codesign --sign -`), not Apple-notarized; the first launch needs one Gatekeeper confirmation.
- **Intel**: the `x86_64` build is cross-compiled, signed and structurally verified, but has never been run on Intel hardware.
- **Untested**: HDR10 / 10-bit colour correctness and Dolby Vision; complex ASS/SSA typesetting plays as styled text.
- **What it writes**: this app's preferences, and recent videos plus resume positions if you enable history. Saving a frame (⇧⌘S) writes the PNG only to the location you pick.

## Feedback and source

Report troubles with the macOS version, Mac model and file type in [Issues](https://github.com/ixiehao/NextFramePlayer/issues/new/choose). Test notes and the compatibility matrix are in [TESTING](docs/TESTING.md).

Verified with Xcode 27.2 and Swift 6.4.2 (Swift tools 5.9); no external SwiftPM dependencies.

```sh
bash Scripts/build-app.sh arm64     # local .app into dist/arm64/
bash Scripts/package-dmg.sh         # drag-to-install DMG into dist/
swift test --disable-sandbox        # run Scripts/make-fixtures.sh first
```

Packaging details are in the [development docs](docs/README.md); what is and is not byte-reproducible is covered in [installer build](docs/INSTALLER-BUILD.md).

## License

[MIT](LICENSE). Third-party components and icons are listed in [NOTICE](docs/NOTICE.md): MediaPlayback (MIT) and Tabler Icons Outline v3.57.0 (MIT). All license texts ship inside the app bundle under *About NextFramePlayer → Licenses*.

- Demo footage in the screenshots and share images is *Tears of Steel* (2012) © Blender Foundation / Blender Institute, used under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) ([project page](https://mango.blender.org/)). The footage is not bundled with the app.
