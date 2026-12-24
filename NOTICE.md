# Third-party components

- MediaPlayback, the existing shared Swift component, is included unchanged in `Vendor/MediaPlayback/Sources`. [MIT license](Vendor/MediaPlayback/LICENSE).
- Tabler Icons Outline v3.57.0, © Paweł Kuna, MIT. A local subset of original SVG icons is included in `Sources/NextFramePlayerKit/Resources/Tabler` with the [license](Sources/NextFramePlayerKit/Resources/Tabler/LICENSE.txt). [Upstream](https://github.com/tabler/tabler-icons/releases/tag/v3.57.0). The v3.61.0 stable release was reviewed on 2026-12-24. The app uses unchanged icons from the shared v3.57.0 selection.
- The prototype depends on system frameworks AppKit, SwiftUI, AVFoundation, CryptoKit and SQLite. FFmpeg may be used to generate silent QA fixtures during development.

All included third-party license texts are carried in the local application bundle.
