import AppKit
import Combine
import CryptoKit
import Foundation
import NextFramePlayerKit

struct CompatibilityEngineAsset: Decodable, Sendable {
    let url: URL
    let fileName: String
    let bytes: Int64
    let sha256: String
    var sourceBytes: Int64? = nil
    var sourceSHA256: String? = nil
    var sourceDownloadURL: URL? = nil

    @MainActor var sourceAsset: Self? {
        guard let sourceBytes, let sourceSHA256 else { return nil }
        let url = sourceDownloadURL ?? StandaloneCompatibility.sourceURL
        return Self(url: url, fileName: url.lastPathComponent, bytes: sourceBytes, sha256: sourceSHA256)
    }

    static var bundled: Self? {
        guard let url = Bundle.main.url(forResource: "CompatibilityEngine", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }

    func verify(_ archive: URL) throws {
        let fileSize = try archive.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard fileSize.map(Int64.init) == bytes else { throw TrustedRuntimeError(code: "COMPONENT_ARCHIVE_MISMATCH") }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard data.count == bytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else {
            throw TrustedRuntimeError(code: "COMPONENT_ARCHIVE_MISMATCH")
        }
    }
}

/// Keep the HTTP response separate from transport and archive failures.
struct ComponentHTTPError: Error {
    let status: Int
}

enum ComponentInstallationFailure: Equatable {
    case http(Int), archive(String), other(String)

    init(_ error: Error) {
        if let http = error as? ComponentHTTPError {
            self = .http(http.status)
        } else if let runtime = error as? TrustedRuntimeError {
            self = .archive(runtime.code)
        } else {
            self = .other(error.localizedDescription)
        }
    }

    @MainActor func message(language: PlayerLanguage) -> String {
        let resolved = language == .system ? PlayerText.systemLanguage(preferences: Locale.preferredLanguages) : language
        switch self {
        case let .http(status):
            switch resolved {
            case .simplifiedChinese: return status == 404 ? "服务器尚未提供此附件（HTTP 404）。" : "下载服务器返回错误（HTTP \(status)）。"
            case .traditionalChinese: return status == 404 ? "伺服器尚未提供此附件（HTTP 404）。" : "下載伺服器傳回錯誤（HTTP \(status)）。"
            case .japanese: return status == 404 ? "配布先に添付ファイルがありません（HTTP 404）。" : "ダウンロード先のエラー（HTTP \(status)）。"
            default: return status == 404 ? "The download attachment is unavailable (HTTP 404)." : "Download server error (HTTP \(status))."
            }
        case let .archive(code):
            switch resolved {
            case .simplifiedChinese: return "附件验证或安装失败（\(code)）。"
            case .traditionalChinese: return "附件驗證或安裝失敗（\(code)）。"
            case .japanese: return "検証またはインストールに失敗しました（\(code)）。"
            default: return "Attachment verification or installation failed (\(code))."
            }
        case let .other(message):
            return message
        }
    }
}

/// Progress belongs to the component card so a user never loses the install context.
@MainActor
final class ComponentInstallationProgress: ObservableObject {
    enum Phase: Equatable {
        case idle, downloading(Int64, Int64), installing, failed(ComponentInstallationFailure)
    }

    @Published private(set) var phase: Phase = .idle
    private var task: URLSessionDownloadTask?
    private var timer: Timer?

    var isActive: Bool {
        switch phase { case .downloading, .installing: return true; default: return false }
    }

    func track(_ task: URLSessionDownloadTask, total: Int64) {
        self.task = task
        phase = .downloading(0, total)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let task = self.task else { return }
                self.phase = .downloading(task.countOfBytesReceived, total)
            }
        }
    }

    func cancel() { task?.cancel() }

    func installing() {
        stopTracking()
        phase = .installing
    }

    func finish(error: Error? = nil) {
        stopTracking()
        if let error, (error as? URLError)?.code != .cancelled {
            phase = .failed(ComponentInstallationFailure(error))
        } else {
            phase = .idle
        }
    }

    private func stopTracking() {
        timer?.invalidate()
        timer = nil
        task = nil
    }
}

/// Displays the actual transfer progress and gives the user an immediate cancel action.
@MainActor
private final class EngineDownloadProgress: NSObject, NSWindowDelegate {
    private let panel: NSPanel
    private let indicator = NSProgressIndicator()
    private let detail = NSTextField(labelWithString: "")
    private let task: URLSessionDownloadTask
    private var timer: Timer?

    init(task: URLSessionDownloadTask, bytes: Int64, title: String, cancel: String) {
        self.task = task
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 140), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        super.init()
        panel.title = title
        panel.delegate = self
        indicator.isIndeterminate = false
        indicator.minValue = 0
        indicator.maxValue = Double(bytes)
        let button = NSButton(title: cancel, target: self, action: #selector(cancelDownload))
        let stack = NSStackView(views: [detail, indicator, button])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        indicator.widthAnchor.constraint(equalToConstant: 324).isActive = true
        panel.contentView = stack
        update(bytes: bytes)
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update(bytes: bytes) }
        }
        panel.center()
        panel.makeKeyAndOrderFront(nil)
    }

    private func update(bytes: Int64) {
        let received = task.countOfBytesReceived
        indicator.doubleValue = Double(received)
        detail.stringValue = String(format: "%.1f / %.1f MB", Double(received) / 1_000_000, Double(bytes) / 1_000_000)
    }

    @objc private func cancelDownload() { task.cancel() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { task.cancel(); return false }
    func finish() { timer?.invalidate(); timer = nil; panel.orderOut(nil) }
}

@MainActor
extension StandaloneCompatibility {
    static func installationDirectory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = support.appendingPathComponent("NextFramePlayer/CompatibilityEngines", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func sourceInstallationDirectory() throws -> URL {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let root = support.appendingPathComponent("NextFramePlayer/CompatibilitySources", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// Check only the matching filename in predictable local locations; the
    /// archive must still pass its pinned SHA-256 in the installer.
    static func localArchive(for asset: CompatibilityEngineAsset) -> URL? {
        let places = [Bundle.main.bundleURL.deletingLastPathComponent()] + FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)
        return places.map { $0.appendingPathComponent(asset.fileName) }.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func fetchArchive(_ asset: CompatibilityEngineAsset, to archive: URL, language: PlayerLanguage, progress: ComponentInstallationProgress?) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        var panel: EngineDownloadProgress?
        defer { panel?.finish() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let task = session.downloadTask(with: asset.url) { temporary, response, error in
                do {
                    if let error { throw error }
                    guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
                    guard response.statusCode == 200 else { throw ComponentHTTPError(status: response.statusCode) }
                    guard let temporary else { throw URLError(.badServerResponse) }
                    try FileManager.default.moveItem(at: temporary, to: archive)
                    continuation.resume()
                } catch { continuation.resume(throwing: error) }
            }
            if let progress {
                progress.track(task, total: asset.bytes)
            } else {
                panel = EngineDownloadProgress(task: task, bytes: asset.bytes, title: Self.copy(language).download, cancel: PlayerText.string("Cancel", language: language))
            }
            task.resume()
        }
        progress?.installing()
    }

    func download(_ asset: CompatibilityEngineAsset, language: PlayerLanguage, installationRoot: URL? = nil, progress: ComponentInstallationProgress? = nil) async throws -> CompatibilityRuntime {
        let root = try installationRoot ?? Self.installationDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = try Self.stagingDirectory(in: root, prefix: "download")
        defer { try? FileManager.default.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("engine.zip")
        try await fetchArchive(asset, to: archive, language: language, progress: progress)
        await Task.yield()
        return try install(archive: archive, asset: asset, root: root)
    }

    func installEngineOneClick(_ asset: CompatibilityEngineAsset, language: PlayerLanguage, progress: ComponentInstallationProgress, root: URL? = nil, localArchive: URL? = nil, searchLocalCandidates: Bool = true) async throws -> CompatibilityRuntime {
        let root = try root ?? Self.installationDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let local = localArchive ?? (searchLocalCandidates ? Self.localArchive(for: asset) : nil) {
            progress.installing()
            await Task.yield()
            do { return try install(archive: local, asset: asset, root: root) }
            catch let error as TrustedRuntimeError where error.code == "COMPONENT_ARCHIVE_MISMATCH" {
                if localArchive != nil { throw error }
            }
        }
        return try await download(asset, language: language, installationRoot: root, progress: progress)
    }

    /// The source archive is verified and extracted as data. The downloaded
    /// source and build scripts are never executed by the player.
    func installSourceOneClick(_ asset: CompatibilityEngineAsset, language: PlayerLanguage, progress: ComponentInstallationProgress, root: URL? = nil, localArchive: URL? = nil, searchLocalCandidates: Bool = true) async throws -> URL {
        let root = try root ?? Self.sourceInstallationDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let local = localArchive ?? (searchLocalCandidates ? Self.localArchive(for: asset) : nil) {
            progress.installing()
            await Task.yield()
            do { return try await installSource(archive: local, asset: asset, root: root) }
            catch let error as TrustedRuntimeError where error.code == "COMPONENT_ARCHIVE_MISMATCH" {
                if localArchive != nil { throw error }
            }
        }
        let staging = try Self.stagingDirectory(in: root, prefix: "download")
        defer { try? FileManager.default.removeItem(at: staging) }
        let archive = staging.appendingPathComponent("source.zip")
        try await fetchArchive(asset, to: archive, language: language, progress: progress)
        await Task.yield()
        return try await installSource(archive: archive, asset: asset, root: root)
    }

    private static func stagingDirectory(in root: URL, prefix: String) throws -> URL {
        let staging = root.appendingPathComponent(".\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return staging
    }

    private nonisolated static func extractVerified(_ archive: URL, asset: CompatibilityEngineAsset, staging: URL) throws -> URL {
        let local = staging.appendingPathComponent("verified.zip")
        try FileManager.default.copyItem(at: archive, to: local)
        let attributes = try local.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard attributes.isRegularFile == true, attributes.isSymbolicLink != true else {
            throw TrustedRuntimeError(code: "COMPONENT_ARCHIVE_MISMATCH")
        }
        try asset.verify(local)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", local.path, staging.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw TrustedRuntimeError(code: "COMPONENT_EXTRACTION_FAILED") }
        return staging.appendingPathComponent(String(asset.fileName.dropLast(4)), isDirectory: true)
    }

    func installSource(archive: URL, asset: CompatibilityEngineAsset, root: URL) async throws -> URL {
        let staging = try Self.stagingDirectory(in: root, prefix: "install")
        defer { try? FileManager.default.removeItem(at: staging) }
        let extracted = try await Task.detached(priority: .userInitiated) {
            try Self.extractVerified(archive, asset: asset, staging: staging)
        }.value
        for required in ["README.md", "sources/ffmpeg-9.1.tar.xz", "sources/mpv-v0.41.0.tar.gz", "arm64/build-records/INPUTS.sha256", "x86_64/build-records/INPUTS.sha256"] {
            guard FileManager.default.fileExists(atPath: extracted.appendingPathComponent(required).path) else {
                throw TrustedRuntimeError(code: "SOURCE_ARCHIVE_INCOMPLETE")
            }
        }
        try asset.sha256.write(to: extracted.appendingPathComponent(".nfp-corresponding-source-sha256"), atomically: true, encoding: .utf8)
        let destination = root.appendingPathComponent("source-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.moveItem(at: extracted, to: destination)
        defaults.set(destination.path, forKey: Self.sourcePreferenceKey)
        return destination
    }

    /// Verify the entire archive before extraction and the engine before saving
    /// its location. A failed attempt cannot replace the previous selection.
    func install(archive: URL, asset: CompatibilityEngineAsset, root: URL) throws -> CompatibilityRuntime {
        let staging = try Self.stagingDirectory(in: root, prefix: "install")
        defer { try? FileManager.default.removeItem(at: staging) }
        let extracted = try Self.extractVerified(archive, asset: asset, staging: staging)
        let destination = root.appendingPathComponent("engine-\(UUID().uuidString)", isDirectory: true)
        // The extracted and installed paths contain the same verified signed engine.
        _ = try verifiedRuntime(at: extracted.appendingPathComponent("G0Runtime", isDirectory: true))
        try FileManager.default.moveItem(at: extracted, to: destination)
        do { return try select(at: destination) }
        catch { try? FileManager.default.removeItem(at: destination); throw error }
    }
}
