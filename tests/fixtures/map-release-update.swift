import Foundation

@main
enum ReleaseUpdateCheck {
    static func main() async {
        let page = URL(string: "https://example.org/download/map/")!
        let manifest = page.appendingPathComponent("version.txt")
        let current = "1.9.4"

        let cases: [(String, ReleaseUpdate.Outcome)] = [
            ("1.10.0\n", .available("1.10.0")),
            ("1.9.4\n", .upToDate),
            ("1.9.3\n", .upToDate),
            ("1.9\n", .invalidVersion),
            ("<!doctype html>1.10.0", .invalidVersion),
            ("1.10.0\n1.9.4", .invalidVersion),
            (String(repeating: " ", count: 128) + "1.10.0", .invalidVersion),
        ]
        for (body, expected) in cases {
            let result = await ReleaseUpdate.check(currentVersion: current, manifest: manifest) { url in
                precondition(url == manifest)
                return Data(body.utf8)
            }
            precondition(result == expected, "\(body.debugDescription): expected \(expected), got \(result)")
        }

        let offline = await ReleaseUpdate.check(currentVersion: current, manifest: manifest) { _ in
            throw URLError(.notConnectedToInternet)
        }
        precondition(offline == .unavailable)

        let badLocalVersion = await ReleaseUpdate.check(currentVersion: "unversioned", manifest: manifest) { _ in
            fatalError("An invalid local version should be reported before connecting")
        }
        precondition(badLocalVersion == .invalidVersion)

        for badPage in [
            "UNSET_WOLFMUX_MAP_DOWNLOAD_PAGE", "http://example.org/map/", "https://example.org/map",
            "https://user@example.org/map/", "https://example.org/map/?redirect=1", "https://example.org/map/#latest",
        ] {
            precondition(ReleaseUpdate.downloadPage(badPage) == nil, "Accepted \(badPage)")
        }
        precondition(ReleaseUpdate.downloadPage(page.absoluteString) == page)
        await checkRedirects(from: manifest)
        print("Passed update checks for newer, same, older, malformed, offline, invalid download URL and redirects")
    }

    private static func checkRedirects(from manifest: URL) async {
        let redirects = UpdateRedirects(host: manifest.host!)
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: manifest)
        defer { session.invalidateAndCancel() }
        let response = HTTPURLResponse(url: manifest, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let cases = [
            ("https://example.org/download/map/current.txt", true),
            ("https://example.org.evil.invalid/version.txt", false),
            ("https://other.example.org/version.txt", false),
            ("http://example.org/version.txt", false),
            ("https://user@example.org/version.txt", false),
            ("https://example.org:8443/version.txt", false),
        ]
        for (address, allowed) in cases {
            let target = URL(string: address)!
            // The task is never resumed. Exercise the same delegate callback used by the network check.
            let redirect: URLRequest? = await withCheckedContinuation { result in
                redirects.urlSession(session, task: task, willPerformHTTPRedirection: response,
                                     newRequest: URLRequest(url: target)) { result.resume(returning: $0) }
            }
            precondition(redirect?.url == (allowed ? target : nil), "Unexpected redirect decision for \(address)")
        }
    }
}
