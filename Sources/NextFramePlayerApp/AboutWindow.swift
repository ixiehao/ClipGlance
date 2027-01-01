import AppKit
import SwiftUI
import NextFramePlayerKit

struct AboutVersion {
    let name: String
    let version: String?
    let build: String?

    init(name: String, version: String?, build: String?) {
        self.name = name
        let version = version.flatMap { $0.isEmpty ? nil : $0 }
        let build = build.flatMap { $0.isEmpty ? nil : $0 }
        self.version = version ?? build
        self.build = version != nil && build != version ? build : nil
    }

    init(bundle: Bundle = .main) {
        self.init(name: bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? PlayerAppBrand.name,
                  version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                  build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
    }

    var copyText: String? {
        guard let version else { return nil }
        if let build { return "\(name) \(version) (\(build))" }
        return "\(name) \(version)"
    }

    @MainActor var displayText: String {
        guard let version else { return PlayerText.string("Version unavailable") }
        if let build {
            return String(format: PlayerText.string("Version %@ (%@)"), version, build)
        }
        return String(format: PlayerText.string("Version %@"), version)
    }

    @MainActor @discardableResult
    func copy(to pasteboard: NSPasteboard) -> Bool {
        guard let copyText else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(copyText, forType: .string)
    }
}

/// Official entry points listed in the About window. The order the window
/// renders them in is the workspace convention: website, source, feedback.
enum ProjectLinks {
    static let websiteRoot = "https://ixiehao.github.io/ClipGlance/"
    static let repository = URL(string: "https://github.com/ixiehao/ClipGlance")!
    static let issues = URL(string: "https://github.com/ixiehao/ClipGlance/issues/new/choose")!
    static let developer = URL(string: "https://github.com/ixiehao")!

    /// The website follows the interface language. English is the default
    /// language of the site, so it stays at the root.
    static func website(for language: PlayerLanguage) -> URL {
        switch language {
        case .english: return URL(string: websiteRoot)!
        case .simplifiedChinese, .traditionalChinese: return URL(string: websiteRoot + "zh/")!
        case .japanese: return URL(string: websiteRoot + "ja/")!
        case .system:
            switch Bundle.preferredLocalizations(from: ["en", "zh-Hans", "zh-Hant", "ja"], forPreferences: Locale.preferredLanguages).first {
            case "zh-Hans", "zh-Hant": return URL(string: websiteRoot + "zh/")!
            case "ja": return URL(string: websiteRoot + "ja/")!
            default: return URL(string: websiteRoot)!
            }
        }
    }
}

@MainActor
final class AboutWindow: NSWindow {
    private let version = AboutVersion()

    init(model: PlayerModel) {
        super.init(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        isRestorable = false
        titleVisibility = .hidden
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        refreshTitle()
        let host = NSHostingView(rootView: AboutView(model: model, version: version))
        contentView = host
        setContentSize(host.fittingSize)
        center()
    }

    func refreshTitle() {
        title = String(format: PlayerText.string("About %@"), version.name)
    }
}

@MainActor
private struct AboutView: View {
    @ObservedObject var model: PlayerModel
    let version: AboutVersion
    @State private var copied = false
    @State private var showingLicenses = false

    var body: some View {
        let _ = model.language
        VStack(spacing: 18) {
            VStack(spacing: 7) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 72, height: 72)
                    .accessibilityHidden(true)
                Text(version.name)
                    .font(.system(size: 24, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Text(version.displayText)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("about-version")
                    if version.copyText != nil {
                        Button(PlayerText.string(copied ? "Copied" : "Copy Version")) {
                            copied = version.copy(to: .general)
                        }
                        .controlSize(.small)
                        .accessibilityLabel(PlayerText.string("Copy Version"))
                        .accessibilityValue(copied ? PlayerText.string("Copied") : "")
                        .accessibilityIdentifier("about-copy-version")
                    }
                }
            }

            Text(PlayerText.string("Fast video browsing for Mac"))
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 6) {
                Link(PlayerText.string("Website"), destination: ProjectLinks.website(for: model.language))
                    .accessibilityIdentifier("about-website")
                Text("·").foregroundStyle(.secondary)
                Link(PlayerText.string("Source Code"), destination: ProjectLinks.repository)
                    .accessibilityIdentifier("about-source")
                Text("·").foregroundStyle(.secondary)
                Link(PlayerText.string("Report an Issue"), destination: ProjectLinks.issues)
                    .accessibilityIdentifier("about-issues")
            }
            .font(.callout)

            HStack(spacing: 0) {
                Text(PlayerText.string("Developed by")).foregroundStyle(.secondary)
                Text(" ")
                Link("ixiehao", destination: ProjectLinks.developer)
                Text(" · ").foregroundStyle(.secondary)
                Button(ComponentSettingsText.localized(model.language).licenseTitle) { showingLicenses = true }
                    .buttonStyle(.link)
                    .accessibilityIdentifier("about-licenses")
            }
            .font(.caption)
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .padding(26)
        .frame(width: 360)
        .task(id: copied) {
            if copied, (try? await Task.sleep(nanoseconds: 1_800_000_000)) != nil {
                copied = false
            }
        }
        .sheet(isPresented: $showingLicenses) {
            AboutLicensesView(model: model)
        }
    }
}

@MainActor
struct AboutLicensesView: View {
    @ObservedObject var model: PlayerModel
    @Environment(\.dismiss) private var dismiss

    private var projectLicense: URL? {
        Bundle.main.url(forResource: "NextFramePlayer-MIT", withExtension: "txt")
    }

    private var mediaPlaybackLicense: URL? {
        Bundle.main.url(forResource: "MediaPlayback-MIT", withExtension: "txt")
    }

    private var tablerLicense: URL? {
        guard let url = Bundle.main.url(forResource: "NextFramePlayer_NextFramePlayerKit", withExtension: "bundle"),
              let bundle = Bundle(url: url) else { return nil }
        return bundle.url(forResource: "LICENSE", withExtension: "txt", subdirectory: "Tabler")
    }

    var body: some View {
        let text = ComponentSettingsText.localized(model.language)
        VStack(alignment: .leading, spacing: 14) {
            Text(text.licenseTitle)
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let directory = Bundle.main.resourceURL?.appendingPathComponent("G0Distribution"),
                       FileManager.default.fileExists(atPath: directory.path) {
                        CompatibilityLicenseNotice(language: model.language)
                    } else {
                        if let asset = model.compatibilityAsset?.sourceAsset {
                            ComponentCard(icon: "list-details", title: text.sourceTitle, purpose: text.sourcePurpose,
                                          detail: String(format: "Apple Silicon · Intel · %.1f MB", Double(asset.bytes) / 1_000_000),
                                          location: model.compatibilitySourceLocation, status: model.compatibilitySourceStatus,
                                          missing: text.sourceMissing, ready: text.sourceReady,
                                          actionTitle: model.compatibilitySourceStatus == .ready ? text.viewSource : text.getSource,
                                          text: text, progress: model.sourceInstallation, busy: model.compatibilitySourcePreparing,
                                          primaryEnabled: true, identifier: "about-corresponding-source") {
                                model.chooseCompatibilitySource()
                            } localAction: { model.chooseCompatibilitySource(localOnly: true) }
                        } else {
                            Text(text.sourcePurpose).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        StandaloneCompatibilityLicenseNotice(language: model.language)
                    }
                    Divider()
                    license(PlayerAppBrand.name, url: projectLicense)
                    Divider()
                    license("MediaPlayback", url: mediaPlaybackLicense)
                    Divider()
                    license("Tabler Icons Outline v3.57.0", url: tablerLicense)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                Button(PlayerText.string("Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("about-licenses-close")
            }
        }
        .padding(20)
        .frame(width: 560, height: 500)
        .environment(\.playerLanguage, model.language)
        .onAppear { model.refreshCompatibilityEngineStatus() }
    }

    private func license(_ component: String, url: URL?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(component).font(.headline)
            Text("MIT").font(.caption).foregroundStyle(.secondary)
            if let url, let text = try? String(contentsOf: url, encoding: .utf8) {
                Text(verbatim: text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(PlayerText.string("License text unavailable"))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
