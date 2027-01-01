import AppKit
import Foundation
import NextFramePlayerKit
import SwiftUI
import UniformTypeIdentifiers

/// The standalone player can use a separately downloaded engine. The Kit's
/// embedded-runtime behavior remains available to its existing callers.
@MainActor
struct StandaloneCompatibility {
    static let preferenceKey = "compatibility.engineDirectory"
    static let sourcePreferenceKey = "compatibility.sourceDirectory"
    static let releaseURL = URL(string: "https://github.com/ixiehao/ClipGlance/releases/tag/v0.2.0")!
    static let sourceURL = URL(string: "https://github.com/ixiehao/ClipGlance/releases/download/v0.2.0/NextFramePlayer-0.2.0-CompatibilitySource.zip")!

    enum EngineStatus { case unchecked, checking, missing, ready, rejected }

    struct Copy {
        let select: String
        let prompt: String
        let notice: String
        let downloads: String
        let download: String
        let offline: String
        let source: String
        let title: String
        let notInstalled: String
        let installed: String
        let checking: String
        let repair: String
        let sourceInfo: String
        let localSource: String
        let check: String
        let purpose: String
    }

    static func copy(_ language: PlayerLanguage) -> Copy {
        let resolved = language == .system ? PlayerText.systemLanguage(preferences: Locale.preferredLanguages) : language
        switch resolved {
        case .simplifiedChinese:
            return Copy(select: "选择兼容播放引擎…", prompt: "在线下载安装，或选择对应 Mac 架构的兼容引擎 ZIP 安装包（也可选择已解压的文件夹）。验证通过后即可使用。", notice: "可选引擎使用 LGPL 2.1 或更新版本许可的 FFmpeg 和 libmpv。完整对应源码、构建说明及许可证在同一版本的独立发行附件中提供。", downloads: "获取引擎及对应源码", download: "下载安装兼容引擎", offline: "从本地安装引擎…", source: "下载第三方源码…", title: "兼容播放引擎", notInstalled: "未安装", installed: "已安装 · 验证通过", checking: "正在检查或安装…", repair: "需要重新安装或选择附件", sourceInfo: "源码包包含 Apple 芯片和 Intel 两种架构的对应源码、构建说明和许可证。下载解压即可查看，播放无需安装源码。", localSource: "打开本地源码…", check: "检查依赖…", purpose: "扩展支持 MKV（H.264、HEVC）、WebM（VP8、VP9）、FLV（H.264、H.263）、AVI（MJPEG + PCM）、OGV（VP8）、TS/M2TS（H.264）及 MPG（MPEG-2），并兼容 MP4 的 hev1。当前引擎缺少 AV1 软件解码；WMV/WMA 音轨及部分 AVI 未完整支持。")
        case .traditionalChinese:
            return Copy(select: "選擇相容播放引擎…", prompt: "線上下載安裝，或選擇對應 Mac 架構的相容引擎 ZIP 安裝包（也可選擇已解壓的資料夾）。驗證通過後即可使用。", notice: "選用引擎使用 LGPL 2.1 或更新版本授權的 FFmpeg 和 libmpv。完整對應原始碼、建置說明及授權在同一版本的獨立發行附件中提供。", downloads: "取得引擎及對應原始碼", download: "下載安裝相容引擎", offline: "從本機安裝引擎…", source: "下載第三方原始碼…", title: "相容播放引擎", notInstalled: "未安裝", installed: "已安裝 · 驗證通過", checking: "正在檢查或安裝…", repair: "需要重新安裝或選擇附件", sourceInfo: "原始碼包包含 Apple 晶片及 Intel 兩種架構的對應原始碼、建置說明和授權。下載解壓即可查看，播放無需安裝原始碼。", localSource: "開啟本機原始碼…", check: "檢查相依性…", purpose: "擴充支援 MKV（H.264、HEVC）、WebM（VP8、VP9）、FLV（H.264、H.263）、AVI（MJPEG + PCM）、OGV（VP8）、TS/M2TS（H.264）及 MPG（MPEG-2），並相容 MP4 的 hev1。目前引擎缺少 AV1 軟體解碼；WMV/WMA 音軌及部分 AVI 尚未完整支援。")
        case .japanese:
            return Copy(select: "互換再生エンジンを選択…", prompt: "オンラインでインストールするか、Mac のアーキテクチャに対応する互換エンジン ZIP または解凍済みフォルダを選択してください。検証後に利用できます。", notice: "オプションのエンジンは LGPL 2.1 以降の FFmpeg と libmpv を使用します。対応する完全なソース、ビルド手順、ライセンスは同じリリースの別添ファイルで提供します。", downloads: "エンジンと対応ソースを取得", download: "互換エンジンをダウンロード", offline: "ローカルからエンジンをインストール…", source: "サードパーティ製ソースをダウンロード…", title: "互換再生エンジン", notInstalled: "未インストール", installed: "インストール済み・検証済み", checking: "確認またはインストール中…", repair: "再インストールまたは添付ファイルの選択が必要", sourceInfo: "Apple シリコンと Intel の対応ソース、ビルド手順、ライセンスを収録。ダウンロードして解凍すると閲覧できます。動画再生にソースのインストールは不要です。", localSource: "ローカルのソースを開く…", check: "依存ツールを確認…", purpose: "MKV（H.264・HEVC）、WebM（VP8・VP9）、FLV（H.264・H.263）、AVI（MJPEG＋PCM）、OGV（VP8）、TS/M2TS（H.264）、MPG（MPEG-2）、MP4 の hev1 に対応。現エンジンは AV1 のソフトウェアデコード非対応。WMV/WMA 音声や一部 AVI は未対応。")
        default:
            return Copy(select: "Select Compatibility Engine…", prompt: "Download the engine online, or choose the engine ZIP for your Mac architecture or its extracted folder. The engine is verified before use.", notice: "The optional engine uses FFmpeg and libmpv under LGPL 2.1 or later. Complete corresponding source, build instructions and licenses are provided as separate attachments to the same release.", downloads: "Get engine and corresponding source", download: "Download Compatibility Engine", offline: "Install Local Engine…", source: "Download Third-Party Source…", title: "Compatibility Engine", notInstalled: "Not installed", installed: "Installed · verified", checking: "Checking or installing…", repair: "Reinstall or choose an attachment", sourceInfo: "The source archive includes both Apple Silicon and Intel corresponding source, build instructions and licenses. Download and extract to view; playback does not require installing source code.", localSource: "Open Local Source…", check: "Check Dependencies…", purpose: "Adds MKV (H.264, HEVC), WebM (VP8, VP9), FLV (H.264, H.263), AVI (MJPEG + PCM), OGV (VP8), TS/M2TS (H.264), MPG (MPEG-2) and MP4 (hev1). This engine lacks AV1 software decoding. WMV/WMA audio and some AVI files lack full support.")
        }
    }

    static func openLocalSource(language: PlayerLanguage) {
        let copy = copy(language)
        let panel = NSOpenPanel()
        panel.title = copy.localSource
        panel.message = copy.sourceInfo
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        NSWorkspace.shared.open(url)
    }

    let defaults: UserDefaults

    var engineLocation: URL? {
        if let path = defaults.string(forKey: Self.preferenceKey) {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        guard let embedded = Bundle.main.resourceURL?.appendingPathComponent("G0Runtime", isDirectory: true),
              FileManager.default.fileExists(atPath: embedded.path) else { return nil }
        return embedded
    }

    func engineStatus() -> EngineStatus {
        guard engineLocation != nil else { return .missing }
        return (try? configured()) != nil ? .ready : .rejected
    }

    func sourceLocation(for asset: CompatibilityEngineAsset) -> URL? {
        guard let path = defaults.string(forKey: Self.sourcePreferenceKey) else { return nil }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        let marker = root.appendingPathComponent(".nfp-corresponding-source-sha256")
        guard (try? String(contentsOf: marker, encoding: .utf8)) == asset.sha256,
              FileManager.default.fileExists(atPath: root.appendingPathComponent("README.md").path),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("sources/ffmpeg-9.1.tar.xz").path),
              FileManager.default.fileExists(atPath: root.appendingPathComponent("sources/mpv-v0.41.0.tar.gz").path) else { return nil }
        return root
    }

    func sourceStatus(for asset: CompatibilityEngineAsset?) -> EngineStatus {
        guard defaults.string(forKey: Self.sourcePreferenceKey) != nil else { return .missing }
        guard let asset, sourceLocation(for: asset) != nil else { return .rejected }
        return .ready
    }

    static func chooseSourceZIP(language: PlayerLanguage) -> URL? {
        let panel = NSOpenPanel()
        let text = copy(language)
        panel.title = text.localSource
        panel.message = text.sourceInfo
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }


    func configured() throws -> CompatibilityRuntime {
        if let path = defaults.string(forKey: Self.preferenceKey) {
            return try verifiedRuntime(at: URL(fileURLWithPath: path, isDirectory: true))
        }
        return try CompatibilityRuntime.configured()
    }

    @discardableResult
    func select(at directory: URL) throws -> CompatibilityRuntime {
        let root = directory.lastPathComponent == "G0Runtime" ? directory : directory.appendingPathComponent("G0Runtime", isDirectory: true)
        let runtime = try verifiedRuntime(at: root)
        defaults.set(root.path, forKey: Self.preferenceKey)
        return runtime
    }

    func prepare(language: PlayerLanguage) async -> CompatibilityRuntime? {
        let copy = Self.copy(language)
        let asset = CompatibilityEngineAsset.bundled
        var errorDescription: String? = nil
        while true {
            let alert = NSAlert()
            alert.messageText = copy.select
            let size = asset.map { String(format: "\n%.1f MB · %@", Double($0.bytes) / 1_000_000, $0.fileName) } ?? ""
            alert.informativeText = [copy.prompt + size, errorDescription].compactMap { $0 }.joined(separator: "\n\n")
            if asset != nil { alert.addButton(withTitle: copy.download) }
            alert.addButton(withTitle: copy.offline)
            alert.addButton(withTitle: PlayerText.string("Cancel", language: language))
            let response = alert.runModal()
            do {
                if let asset, response == .alertFirstButtonReturn {
                    return try await download(asset, language: language)
                }
                if response == (asset == nil ? .alertFirstButtonReturn : .alertSecondButtonReturn) {
                    return try choose(language: language)
                }
                return nil
            } catch {
                if (error as? URLError)?.code == .cancelled { return nil }
                errorDescription = ComponentInstallationFailure(error).message(language: language)
            }
        }
    }

    func chooseEngineLocation(language: PlayerLanguage) -> URL? {
        let copy = Self.copy(language)
        let panel = NSOpenPanel()
        panel.title = copy.select
        panel.message = copy.prompt
        panel.canChooseFiles = CompatibilityEngineAsset.bundled != nil
        panel.allowedContentTypes = [.zip]
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    func choose(language: PlayerLanguage) throws -> CompatibilityRuntime? {
        guard let selected = chooseEngineLocation(language: language) else { return nil }
        if selected.pathExtension.lowercased() == "zip", let asset = CompatibilityEngineAsset.bundled {
            return try install(archive: selected, asset: asset, root: Self.installationDirectory())
        }
        return try select(at: selected)
    }

    func verifiedRuntime(at root: URL) throws -> CompatibilityRuntime {
        let env = ProcessInfo.processInfo.environment
        var configuration = BackendConfiguration(library: root.appendingPathComponent("runtime/lib/libmpv.2.dylib"))
        configuration.audioOutput = env["NFP_G0_GUI_AUDIO"] ?? "coreaudio"
        configuration.audioDevice = env["NFP_G0_GUI_AUDIO_DEVICE"]
        configuration.audioDelay = Double(env["NFP_G0_GUI_AUDIO_DELAY"] ?? "0") ?? 0
        let runtime = CompatibilityRuntime(configuration: configuration, trustedRoot: root)
        guard runtime.trustedAvailable else {
            throw TrustedRuntimeError(code: runtime.trustedError ?? "TRUSTED_RUNTIME_REJECTED")
        }
        return runtime
    }
}

struct StandaloneCompatibilityLicenseNotice: View {
    let language: PlayerLanguage

    var body: some View {
        let copy = StandaloneCompatibility.copy(language)
        VStack(alignment: .leading, spacing: 4) {
            Text("FFmpeg / libmpv · LGPL 2.1+").font(.headline)
            Text(copy.notice).font(.caption).foregroundStyle(.secondary)
            if let directory = Bundle.main.resourceURL?.appendingPathComponent("CompatibilityLicenses"),
               FileManager.default.fileExists(atPath: directory.path) {
                Button(PlayerText.string("Licenses & Acknowledgements", language: language)) {
                    NSWorkspace.shared.activateFileViewerSelecting([directory])
                }.buttonStyle(.link)
            }
            Link(copy.downloads, destination: StandaloneCompatibility.releaseURL)
            Link(copy.source, destination: StandaloneCompatibility.sourceURL)
        }
    }
}
