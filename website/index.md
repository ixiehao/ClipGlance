# NextFramePlayer — lightweight frame-by-frame Mac player

> Free, lightweight, native macOS player for frame-by-frame review: decoded filmstrip, ⌘J timecode jump, PNG frame export and an embeddable Swift kit.

<https://ixiehao.github.io/NextFramePlayer/>

NextFramePlayer is a free, MIT-licensed macOS video player built to stop on one exact frame: a decoded filmstrip under the timeline, frame stepping, a ⌘J timecode jump, an A–B loop and PNG export. The same player ships as NextFramePlayerKit, a Swift package that other Mac apps embed.

## Features

- **Filmstrip**: every cell is a complete frame at the video's own aspect ratio, up to 62 points tall — six cells in a narrow window, up to sixteen in a wide one. Choose the whole clip, 10 seconds or 30 seconds; click a cell to land on that frame, or drag across the strip to browse.
- **Timecode and frame stepping**: ⌘J opens a jump field that accepts `6.5`, `00:00:06.500` or full-width digits. J / L move five seconds; Left and Right step one frame (hold Shift for five, Option to jump to start or end); Up and Down change volume in 5% steps.
- **Subtitles and audio tracks**: embedded tracks, or SRT, WebVTT and ASS/SSA files with a sync offset; a matching subtitle file next to the video is picked up automatically.
- **Picture in picture and full screen**: the system picture-in-picture window shares one playback session with the main window.
- **A–B range loop**: mark A and B on the timeline to watch one moment again.
- **Save a frame**: ⇧⌘S writes the confirmed frame as a full-resolution PNG to the location you choose, with rotation applied and no subtitles or controls; ⌥⌘C copies it instead. The source video is never modified.
- **Private by default**: History is off until you enable it; turning it off clears recent videos and positions. Opening a file starts paused by default. No account or telemetry; the app checks for updates and downloads the optional engine or source only when requested.

## Formats

NextFramePlayer 0.2.0 supports the tested combinations below when its full playback components are available. Files with the same extension may use different codecs.

### Supported

| Format / codec | Support |
| --- | --- |
| MP4 · H.264 (8/10-bit), HEVC (hvc1 / hev1), MPEG-4 Part 2, AV1 | Supported |
| M4V · H.264, MPEG-4 Part 2 | Supported |
| MOV · H.264, HEVC (hvc1), ProRes 422 HQ, MJPEG, DV | Supported |
| MKV · H.264, HEVC, AV1 | Supported |
| WebM · VP8, VP9 | Supported |
| AVI · MJPEG + PCM | Supported |
| FLV · H.264, H.263 | Supported |
| TS · H.264, MPEG-2 | Supported |
| M2TS · H.264 | Supported |
| MPG · MPEG-1, MPEG-2 | Supported |
| OGV · VP8 | Supported |
| HEVC HDR10 (10-bit) | Supported |

### Not supported yet

| Format / codec | Support |
| --- | --- |
| AVI · H.264 + MP3 | Not supported |
| AVI · MPEG-4 Part 2 + MP3 | Not supported |
| AVI · MJPEG + MP3 / DV | Not supported |
| WMV · WMV2 + WMA | Not supported |
| MP4 · VP9 | Not supported |
| TS / M2TS · HEVC | Not supported |
| Dolby Vision | Not supported |

AVI/H.264/MP3: the tested file has invalid timestamps at the end. WMV2: the picture decodes, but WMA audio was unavailable. For HDR10, video decoding works; correct HDR/SDR colours are unverified. Other entries without confirmed full playback support are listed as not supported yet.

Audio and subtitles: AAC, AC-3, E-AC-3, ALAC, FLAC, PCM and DTS have working tested combinations; embedded mov_text and external SRT, WebVTT and ASS/SSA have been tested. Support depends on the file and track.

Based on synthetic format samples, including 24 decoder and seek tests (23 complete video samples). Actual support varies with the codec and tracks; physical Intel and older macOS remain unverified.

If the file does not open, use Settings → Compatibility Engine or Help → Check Dependencies… to install the optional playback engine, then choose File → Open with Compatibility Backend…. If it still fails, MP4Flow can convert it to a compatible MP4.

[MP4Flow](https://github.com/ixiehao/MP4Flow) · [#formats](https://ixiehao.github.io/NextFramePlayer/#formats)

## Kit

- [NextFramePlayerKit](https://github.com/ixiehao/NextFramePlayer/blob/main/docs/README.md) is the same player as a Swift package; the app itself uses it. Version 0.3.1 (tag `Kit-v0.3.1`). ShotMap, VideoLocator and MP4Flow embed it.

## Download

**NextFramePlayer 0.2.0 (21) · Kit 0.3.1 · macOS 13+**

- [Mac with Apple silicon DMG · 1.38 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon.dmg) · [Optional engine ZIP · 13.12 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-AppleSilicon-CompatibilityEngine.zip)
- [Intel Mac DMG · 1.46 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel.dmg) · [Optional engine ZIP · 14.18 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-Mac-Intel-CompatibilityEngine.zip)
- [SHA-256 checksums](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/SHA256SUMS.txt)

Choose the DMG for your Mac, open it and drag NextFramePlayer to Applications. Both DMGs and apps are Developer ID signed and Apple-notarized. Intel was tested under Rosetta; physical Intel hardware and older supported macOS versions await verification.

1. Open the DMG and drag NextFramePlayer to Applications. Launch it from Applications.
2. For additional video formats, open Settings → Compatibility Engine or Help → Check Dependencies… and select Download Compatibility Engine.
3. For offline installation, download the engine ZIP for your Mac and select it from Install Local Engine…. The third-party source archive is available separately.

The optional playback engine uses FFmpeg and libmpv under LGPL 2.1 or later. The corresponding source archive includes both architectures, license texts, patches, build tools and replacement instructions. Source installation is unnecessary for playback. [Third-party corresponding source ZIP · 68.23 MB](https://github.com/ixiehao/NextFramePlayer/releases/download/v0.2.0/NextFramePlayer-0.2.0-CompatibilitySource.zip).

## Source

- [GitHub](https://github.com/ixiehao/NextFramePlayer) · [MIT License](https://github.com/ixiehao/NextFramePlayer/blob/main/LICENSE) · [Third-party notices](https://github.com/ixiehao/NextFramePlayer/blob/main/NOTICE.md)
- [Release v0.2.0](https://github.com/ixiehao/NextFramePlayer/releases/tag/v0.2.0)

## Demo footage

- Website screenshots and share images show *Tears of Steel* (2012) © Blender Foundation / Blender Institute, licensed under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/) ([project page](https://mango.blender.org/)). The footage is not bundled with the app.

## Other languages

- [简体中文](https://ixiehao.github.io/NextFramePlayer/zh/index.md)
- [日本語](https://ixiehao.github.io/NextFramePlayer/ja/index.md)

Thanks to Paweł Kuna and the Tabler Icons contributors for the MIT-licensed interface icons. [Tabler Icons](https://github.com/tabler/tabler-icons) · [MIT](assets/tabler-icons-LICENSE.txt).
