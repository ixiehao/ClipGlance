# Licenses

ClipGlance (formerly NextFramePlayer) is distributed under the [MIT license](../LICENSE).

## Third-party components

- MediaPlayback, the existing shared Swift component, is included unchanged in `Vendor/MediaPlayback/Sources`. [MIT license](../Vendor/MediaPlayback/LICENSE).
- Tabler Icons Outline v3.57.0, © Paweł Kuna, MIT. A local subset of original SVG icons is included in `Sources/NextFramePlayerKit/Resources/Tabler` with the [license](../Sources/NextFramePlayerKit/Resources/Tabler/LICENSE.txt). [Upstream](https://github.com/tabler/tabler-icons/releases/tag/v3.57.0). The [v3.62.0 stable release](https://github.com/tabler/tabler-icons/releases/tag/v3.62.0) was reviewed on 2026-12-25. Build 11 added `chevron-down` for the speed menu, and Build 12 includes the pinned original `badge-cc` SVG for subtitles and uses `layout-sidebar-right` for the unified sidebar. Build 13 adds the pinned `picture-in-picture` SVG. All custom control symbols use the included Tabler SVGs; native macOS window controls remain system controls.
- The prototype depends on system frameworks AppKit, SwiftUI, AVFoundation, AVKit, ImageIO, CryptoKit and SQLite. FFmpeg may be used to generate synthetic QA fixtures during development.

The project license and all included third-party license texts are carried in the local application bundle.

## Optional compatibility runtime and acknowledgements

Thanks to Paweł Kuna and the Tabler Icons contributors, MediaPlayback contributors, the FFmpeg project and the mpv project. The optional runtime bundles FFmpeg and libmpv (LGPL 2.1 or later) with exact corresponding source, patches, licenses and local replacement instructions. See the [LGPL distribution notice](https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/LGPL-NOTICE.txt). The project app icon is the maintainer-approved custom design in `Packaging/AppIcon.sketch`.

## Demonstration media

Website demonstration screenshots and share artwork may show frames from *Tears of Steel* (2012), © Blender Foundation / Blender Institute, under [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/). Source: [Blender Studio](https://studio.blender.org/projects/tears-of-steel/). The frames are displayed in our application screenshots or cropped/resized for layout. We thank the film creators. This attribution does not imply their endorsement. The film soundtrack is not distributed in these App packages.
