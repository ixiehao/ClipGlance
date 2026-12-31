import AppKit
import SwiftUI

/// Attribution and access to the corresponding source shipped with the optional runtime.
public struct CompatibilityLicenseNotice: View {
    private let language: PlayerLanguage

    public init(language: PlayerLanguage = .system) {
        self.language = language
    }

    public var body: some View {
        if let directory = Bundle.main.resourceURL?.appendingPathComponent("G0Distribution"),
           FileManager.default.fileExists(atPath: directory.appendingPathComponent("README-Release.md").path) {
            VStack(alignment: .leading, spacing: 4) {
                Text("FFmpeg / libmpv · LGPL 2.1+").font(.headline)
                Text(PlayerText.string("Compatibility libraries notice", language: language))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(PlayerText.string("Show compatibility licenses and source", language: language)) {
                    NSWorkspace.shared.activateFileViewerSelecting([directory])
                }
                .buttonStyle(.link)
                .accessibilityIdentifier("compatibility-license-source")
            }
        }
    }
}
