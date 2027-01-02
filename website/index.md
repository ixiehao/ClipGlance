# NextFramePlayer — lightweight frame-by-frame Mac player

> Free, lightweight, native macOS player for frame-by-frame review: decoded filmstrip, ⌘J timecode jump, PNG frame export and an embeddable Swift kit.

<https://ixiehao.github.io/NextFramePlayer/>

NextFramePlayer is a free, MIT-licensed macOS video player built to stop on one exact frame: a decoded filmstrip under the timeline, frame stepping, a ⌘J timecode jump, an A–B loop and PNG export. The locally renamed player is available as ClipGlanceKit, a Swift package that other Mac apps embed.

## Features

- **Filmstrip**: every cell is a complete frame at the video's own aspect ratio, up to 62 points tall — six cells in a narrow window, up to sixteen in a wide one. Choose the whole clip, 10 seconds or 30 seconds; click a cell to land on that frame, or drag across the strip to browse.
- **Timecode and frame stepping**: ⌘J opens a jump field that accepts `6.5`, `00:00:06.500` or full-width digits. J / L move five seconds; Left and Right step one frame (hold Shift for five, Option to jump to start or end); Up and Down change volume in 5% steps.
- **Subtitles and audio tracks**: embedded tracks, or SRT, WebVTT and ASS/SSA files with a sync offset; a matching subtitle file next to the video is picked up automatically.
- **Picture in picture and full screen**: the system picture-in-picture window shares one playback session with the main window.
- **A–B range loop**: mark A and B on the timeline to watch one moment again.
- **Save a frame**: ⇧⌘S writes the confirmed frame as a full-resolution PNG to the location you choose, with rotation applied and no subtitles or controls; ⌥⌘C copies it instead. The source video is never modified.
- **Private by default**: history is off until you enable it; no account, no telemetry. The only network request checks GitHub for a newer stable release, at launch and from Help → Check for Updates….

## Formats

- Opens: H.264 (avc1, including High 10 10-bit) in .mp4, .mov, .m4v and .ts; HEVC tagged hvc1 in .mp4 and .mov, including HDR10 10-bit; ProRes 422 HQ in .mov; MPEG-2 in .mpg; AAC audio tracks; embedded mov_text and sidecar SRT, WebVTT and ASS/SSA.
- Does not open: HEVC tagged hev1, MKV, WebM (VP9), AVI (MPEG-4 Part 2), WMV and FLV; AV1 (av01) does not decode on an M1 Pro.
- Files that will not open can be converted to MP4 with [MP4Flow](https://github.com/ixiehao/MP4Flow).
- Measured on 2026-12-26 with macOS 27.3 on an Apple M1 Pro; the page carries both tables at [#formats](https://ixiehao.github.io/NextFramePlayer/#formats).

## Kit

- [ClipGlanceKit](https://github.com/ixiehao/NextFramePlayer/blob/main/docs/README.md) is the same player as a Swift package; the app itself uses it. The published historical module is NextFramePlayerKit 0.2.2 (tag `Kit-v0.2.2`). ClipGlanceKit is the local development name. ShotMap, VideoLocator and MP4Flow embed it.

## Download

- Version 0.1.0 (16), the stable release from tag v0.1.0. MIT licence, about 2 MB installed, macOS 13.0 or later on Apple silicon or Intel.
- [Apple silicon DMG](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-AppleSilicon.dmg.sha256)
- [Intel DMG](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-Intel.dmg) · [SHA-256](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.1.0/NextFramePlayer-0.1.0-Mac-Intel.dmg.sha256)
- Ad-hoc signed and not notarized: the first launch needs System Settings → Privacy & Security → Open Anyway.

## Source

- [GitHub](https://github.com/ixiehao/NextFramePlayer) · [MIT License](https://github.com/ixiehao/NextFramePlayer/blob/main/LICENSE) · [Third-party notices](https://github.com/ixiehao/NextFramePlayer/blob/main/docs/NOTICE.md)
- [Release v0.1.0](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.1.0)

## Demo footage

- Website screenshots and share images show *Tears of Steel* (2012) © Blender Foundation / Blender Institute, licensed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) ([project page](https://mango.blender.org/)). The footage is not bundled with the app.

## Other languages

- [简体中文](https://ixiehao.github.io/NextFramePlayer/zh/index.md)
- [日本語](https://ixiehao.github.io/NextFramePlayer/ja/index.md)
