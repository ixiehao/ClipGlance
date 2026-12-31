import AppKit
import Foundation
import NextFramePlayerKit

/// Checks only the official stable release page. Never follows redirects or downloads an installer.
@MainActor
final class UpdateChecker {
    enum Result: Equatable {
        case current, noRelease, available(String, URL), failed
    }
    private let defaults: UserDefaults
    private var task: Task<Result, Never>?
    private let endpoint = URL(string: "https://github.com/ixiehao/ClipGlance/releases/latest")!
    private let backoffKey = "update.retryAfter"
    private let notifiedKey = "update.notifiedVersion"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func check(manual: Bool, window: NSWindow?) {
        let request = task ?? Task { await fetch() }
        task = request
        Task { [weak self, weak window] in
            let result = await request.value
            guard let self else { return }
            self.task = nil
            if !manual {
                guard case let .available(version, _) = result,
                      self.defaults.string(forKey: self.notifiedKey) != version else { return }
                self.defaults.set(version, forKey: self.notifiedKey)
            }
            let alert = NSAlert()
            switch result {
            case .current:
                alert.messageText = PlayerText.string("You're up to date.")
            case .noRelease:
                alert.messageText = PlayerText.string("No stable release is available yet.")
            case .failed:
                alert.messageText = PlayerText.string("Could not check for updates.")
                alert.informativeText = PlayerText.string("Check your connection and try again later.")
            case let .available(version, url):
                alert.messageText = PlayerText.string("A new version is available.")
                alert.informativeText = String(format: PlayerText.string("Version %@ is available."), version)
                alert.addButton(withTitle: PlayerText.string("View Release"))
                alert.addButton(withTitle: PlayerText.string("Not Now"))
                if let window {
                    alert.beginSheetModal(for: window) { response in
                        if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
                    }
                } else if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
                return
            }
            alert.addButton(withTitle: PlayerText.string("OK"))
            if let window { alert.beginSheetModal(for: window, completionHandler: nil) } else { alert.runModal() }
        }
    }

    private func fetch() async -> Result {
        if defaults.double(forKey: backoffKey) > Date().timeIntervalSince1970 { return .failed }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (_, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { return .failed }
            if http.statusCode == 429 || http.statusCode == 403 {
                let delay = Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 3600
                defaults.set(Date().timeIntervalSince1970 + max(60, delay), forKey: backoffKey)
                return .failed
            }
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            return Self.interpret(http, endpoint: endpoint, current: current)
        } catch { return .failed }
    }

    static func interpret(_ http: HTTPURLResponse, endpoint: URL, current: String) -> Result {
            if http.statusCode == 404 { return .noRelease }
            guard (300...399).contains(http.statusCode), let location = http.value(forHTTPHeaderField: "Location"),
                  let url = URL(string: location, relativeTo: endpoint)?.absoluteURL,
                  url.scheme == "https", url.host?.lowercased() == "github.com",
                  url.user == nil, url.password == nil, url.port == nil,
                  url.query == nil, url.fragment == nil else { return .failed }
            let releasePaths = ["/ixiehao/ClipGlance/releases", "/ixiehao/NextFramePlayer/releases"]
            if releasePaths.contains(url.path) { return .noRelease }
            guard let prefix = releasePaths.map({ $0 + "/tag/" }).first(where: { url.path.hasPrefix($0) }) else { return .failed }
            let tag = String(url.path.dropFirst(prefix.count))
            guard let version = Self.version(tag) else { return .noRelease }
            guard let installed = Self.version(current) else { return .failed }
            return Self.isNewer(version, than: installed) ? .available(tag, url) : .current
    }

    static func version(_ tag: String) -> [Int]? {
        let value = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(parts.count), parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy(\.isNumber) }),
              parts.allSatisfy({ Int($0) != nil }) else { return nil }
        return parts.compactMap { Int($0) }
    }
    static func isNewer(_ lhs: [Int], than rhs: [Int]) -> Bool {
        for index in 0..<max(lhs.count, rhs.count) {
            let a = index < lhs.count ? lhs[index] : 0
            let b = index < rhs.count ? rhs[index] : 0
            if a != b { return a > b }
        }
        return false
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
