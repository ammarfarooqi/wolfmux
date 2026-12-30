import AppKit
import Foundation

enum ReleaseUpdate {
    static let downloadPageAddress = "https://ammarfarooqi.github.io/wolfmux/download/"
    private static let limit = 128

    enum Outcome: Equatable {
        case available(String)
        case upToDate
        case invalidVersion
        case unavailable
    }

    static func downloadPage(_ address: String = downloadPageAddress) -> URL? {
        guard let parts = URLComponents(string: address),
              parts.scheme == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.query == nil, parts.fragment == nil, parts.path.hasSuffix("/") else { return nil }
        return parts.url
    }

    static func check(
        currentVersion: String,
        manifest: URL,
        load: (URL) async throws -> Data = fetch
    ) async -> Outcome {
        guard let current = versionParts(currentVersion) else { return .invalidVersion }
        do {
            let data = try await load(manifest)
            guard data.count <= limit, let body = String(data: data, encoding: .utf8) else { return .invalidVersion }
            let version = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let published = versionParts(version) else { return .invalidVersion }
            return current.lexicographicallyPrecedes(published) ? .available(version) : .upToDate
        } catch {
            return .unavailable
        }
    }

    private static func versionParts(_ version: String) -> [UInt]? {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { UInt($0) }
        guard numbers.count == 3,
              zip(parts, numbers).allSatisfy({ $0 == String($1) }) else { return nil }
        return numbers
    }

    private static func fetch(_ url: URL) async throws -> Data {
        guard url.scheme == "https", let host = url.host else { throw URLError(.unsupportedURL) }

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 5
        config.timeoutIntervalForResource = 10
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.httpAdditionalHeaders = ["User-Agent": "Wolfmux-Map", "Accept-Language": "en"]
        let session = URLSession(configuration: config, delegate: UpdateRedirects(host: host), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (bytes, response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.expectedContentLength <= limit else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}

/// A redirect may stay on the download host over HTTPS. The browser URL is never taken from the response.
final class UpdateRedirects: NSObject, URLSessionTaskDelegate {
    private let host: String

    init(host: String) {
        self.host = host
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard let target = request.url, target.scheme == "https", target.host == host,
              target.user == nil, target.password == nil, target.port == nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

@MainActor
final class ReleaseUpdateMenu: NSObject, NSMenuItemValidation {
    static let shared = ReleaseUpdateMenu()
    private let disabledKey = "WolfmuxMapUpdateChecksDisabled"
    private var isChecking = false

    func addItems(to menu: NSMenu) {
        guard ReleaseUpdate.downloadPage() != nil else { return }
        let check = menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        check.target = self
        let enable = menu.addItem(withTitle: "Allow Update Checks", action: #selector(toggleChecks), keyEquivalent: "")
        enable.target = self
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleChecks) {
            item.state = checksDisabled ? .off : .on
            return !isChecking
        }
        return !checksDisabled && !isChecking
    }

    private var checksDisabled: Bool { UserDefaults.standard.bool(forKey: disabledKey) }

    @objc private func toggleChecks() {
        UserDefaults.standard.set(!checksDisabled, forKey: disabledKey)
    }

    @objc private func checkForUpdates() {
        guard !checksDisabled, !isChecking, let page = ReleaseUpdate.downloadPage() else { return }
        isChecking = true
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        Task {
            defer { isChecking = false }
            let outcome = await ReleaseUpdate.check(currentVersion: version, manifest: page.appendingPathComponent("version.txt"))
            let alert = NSAlert()
            switch outcome {
            case .available(let published):
                alert.messageText = "Wolfmux Map \(published) is available."
                alert.informativeText = "If you installed with Homebrew, use Homebrew to update. You can also visit the download page."
                alert.addButton(withTitle: "Open Download Page")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() == .alertFirstButtonReturn {
                    NSWorkspace.shared.open(page)
                }
            case .upToDate:
                alert.messageText = "Wolfmux Map is up to date."
                alert.runModal()
            case .invalidVersion, .unavailable:
                alert.messageText = "Could not check for updates."
                alert.informativeText = "Try again later."
                alert.runModal()
            }
        }
    }
}
