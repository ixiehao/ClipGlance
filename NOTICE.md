# Third-party components

- MediaPlayback, the existing shared Swift component, is included unchanged in `Vendor/MediaPlayback/Sources`. [MIT license](Vendor/MediaPlayback/LICENSE).
- Tabler Icons Outline v3.57.0, © Paweł Kuna, MIT. A local subset of original SVG icons is included in `Sources/NextFramePlayerKit/Resources/Tabler` with the [license](Sources/NextFramePlayerKit/Resources/Tabler/LICENSE.txt). [Upstream](https://github.com/tabler/tabler-icons/releases/tag/v3.57.0). The [v3.62.0 stable release](https://github.com/tabler/tabler-icons/releases/tag/v3.62.0) was reviewed on 2026-12-25. Build 11 retains the existing v3.57.0 selection and adds the original `chevron-down` SVG for the speed menu. All custom control symbols use the included Tabler SVGs; native macOS window controls remain system controls.
- The prototype depends on system frameworks AppKit, SwiftUI, AVFoundation, CryptoKit and SQLite. FFmpeg may be used to generate silent QA fixtures during development.

All included third-party license texts are carried in the local application bundle.
