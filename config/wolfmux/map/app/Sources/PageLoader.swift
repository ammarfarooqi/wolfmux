import Foundation
import WebKit

/// Answers every request of the page from the map server. The page has the address
/// wolfmux-map://app/, which no browser and no other program can open.
final class PageLoader: NSObject, WKURLSchemeHandler {
    static let scheme = "wolfmux-map"
    static let home = URL(string: "wolfmux-map://app/")!
    private static let passedOn = ["Content-Type", "X-Wolfmux-Map-Token", "X-Map-Ticket", "X-Map-Term"]

    private static let personHeader = "X-Map-Person"
    private static let lockCheckSeconds: TimeInterval = 2

    /// Whether the person is at the window. Without one, no key of the page goes on under the switch.
    var presence: Presence?
    /// The page has turned the switch off, or tried to.
    var onTypingChange: (() -> Void)?
    /// The page has just prepared an answer list. A hint to look, and nothing more: what the list
    /// says comes from teamctl.
    var onPrepared: (() -> Void)?
    /// The page locks its terminals. A Touch ID prompt that still waits must go at once.
    var onLock: (() -> Void)?
    private var streams = Set<ObjectIdentifier>()
    private var lockCheck: Timer?
    let channel: Channel
    private let queue = DispatchQueue(label: "map.requests", attributes: .concurrent)
    /// Tasks WebKit still wants answered. Main thread only: answering a stopped one crashes.
    private var waiting = [ObjectIdentifier: Exchange]()

    init(channel: Channel) {
        self.channel = channel
    }

    static func isOwnPage(_ url: URL?) -> Bool {
        url?.scheme == scheme && url?.host == home.host
    }

    func webView(_ webView: WKWebView, start task: WKURLSchemeTask) {
        let request = task.request
        guard let url = request.url, PageLoader.isOwnPage(url), PageLoader.isOwnPage(request.mainDocumentURL),
              let target = PageLoader.target(of: url) else {
            task.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let method = request.httpMethod ?? "GET"
        if PageLoader.lockTargets.contains(target) { onLock?() }
        let isStream = PageLoader.isTerminalOutput(target)
        let isTyping = PageLoader.isTyping(target)
        // Used up by any opening, also by one that a locked screen refuses.
        let isAfterProof = target == PageLoader.openTarget && presence?.takeOpening() == true
        if (isStream || isTyping) && presence?.isScreenOpen != true {
            answer(task, url: url, PageLoader.nobodyThere)
            return
        }
        let isPerson = isTyping && (isAfterProof || presence?.isActing == true)
        let headers = PageLoader.headers(for: request, method: method)
            + (isPerson ? [(PageLoader.personHeader, "1")] : [])
        let body = request.httpBody ?? Data()
        let id = ObjectIdentifier(task)
        let exchange = Exchange()
        waiting[id] = exchange
        if isStream { watch(id) }
        queue.async { [channel] in
            var hasBegun = false
            let result = Result {
                try channel.send(method: method, target: target, headers: headers, body: body, exchange: exchange) { part in
                    let isFirst = !hasBegun
                    hasBegun = true
                    // Waits for the page's turn, so that a busy page slows the server down.
                    DispatchQueue.main.sync { self.pass(part, isFirst: isFirst, to: task, id: id, url: url) }
                }
            }
            DispatchQueue.main.async {
                self.finish(task, id: id, url: url, result: result, isStream: hasBegun)
                if target == PageLoader.offTarget { self.onTypingChange?() }
            }
        }
    }

    func webView(_ webView: WKWebView, stop task: WKURLSchemeTask) {
        waiting.removeValue(forKey: ObjectIdentifier(task))?.cancel()
    }

    // MARK: - Terminals

    private static let offTarget = "/api/term/off"
    private static let lockTargets: Set = [offTarget, "/api/term/lock"]
    private static let openTarget = "/api/term/open"
    /// The answer of the server when nobody acts at the window.
    private static let nobodyThere = Reply(
        status: 403, headers: ["Content-Type": "application/json; charset=utf-8", "Cache-Control": "no-store"],
        body: Data(#"{"error": "person", "text": "Click the screen and type again."}"#.utf8))

    /// Opening a terminal and typing into one. The server refuses any other way of writing these.
    static func isTyping(_ target: String) -> Bool {
        target == openTarget || target.range(of: #"^/api/term/[0-9a-f]{16}/in$"#, options: .regularExpression) != nil
    }

    static func isTerminalOutput(_ target: String) -> Bool {
        target.hasPrefix("/api/term/") && target.hasSuffix("/out")
    }

    private func answer(_ task: WKURLSchemeTask, url: URL, _ reply: Reply) {
        guard let response = PageLoader.response(to: url, reply) else { return }
        task.didReceive(response)
        task.didReceive(reply.body)
        task.didFinish()
    }

    /// Reads the state of the screen itself: a notice about it can come from any program.
    private func watch(_ id: ObjectIdentifier) {
        streams.insert(id)
        guard lockCheck == nil else { return }
        lockCheck = Timer.scheduledTimer(withTimeInterval: PageLoader.lockCheckSeconds, repeats: true) { [weak self] _ in
            self?.endStreamsOfLockedScreen()
        }
    }

    func endStreamsOfLockedScreen() {
        streams = streams.filter { waiting[$0] != nil }
        if presence?.isScreenOpen != true { streams.forEach { waiting[$0]?.cancel() } }
        guard streams.isEmpty else { return }
        lockCheck?.invalidate()
        lockCheck = nil
    }

    private func pass(_ part: Reply, isFirst: Bool, to task: WKURLSchemeTask, id: ObjectIdentifier, url: URL) {
        guard waiting[id] != nil else { return }
        if isFirst, let response = PageLoader.response(to: url, part) { task.didReceive(response) }
        if !part.body.isEmpty { task.didReceive(part.body) }
    }

    private func finish(
        _ task: WKURLSchemeTask, id: ObjectIdentifier, url: URL, result: Result<Reply, Error>, isStream: Bool
    ) {
        guard waiting.removeValue(forKey: id) != nil else { return }
        guard case .success(let reply) = result, let response = PageLoader.response(to: url, reply) else {
            task.didFailWithError(URLError(.networkConnectionLost))
            return
        }
        if !isStream {
            task.didReceive(response)
            task.didReceive(reply.body)
        }
        task.didFinish()
        if (200..<300).contains(reply.status), PageLoader.isPrepare(task.request) { onPrepared?() }
    }

    static func isPrepare(_ request: URLRequest) -> Bool {
        struct Command: Decodable { let kind: String }
        guard request.httpMethod == "POST", request.url?.path == "/api/commands", let body = request.httpBody,
              let command = try? JSONDecoder().decode(Command.self, from: body) else { return false }
        return command.kind != "discard"
    }

    private static func response(to url: URL, _ reply: Reply) -> HTTPURLResponse? {
        HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)
    }

    /// The path and query exactly as the page wrote them; a line break cannot pass.
    static func target(of url: URL) -> String? {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = parts.percentEncodedPath.isEmpty ? "/" : parts.percentEncodedPath
        let target = parts.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
        return target.utf8.allSatisfy { $0 > 32 && $0 < 127 } ? target : nil
    }

    /// The page chooses only the headers in `passedOn`. The rest say what the app knows:
    /// its one window shows its own page and nothing else.
    static func headers(for request: URLRequest, method: String) -> [(String, String)] {
        let chosen = passedOn.compactMap { name -> (String, String)? in
            guard let value = request.value(forHTTPHeaderField: name),
                  value.utf8.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }
            return (name, value)
        }
        let own = [("Sec-Fetch-Site", "same-origin")]
        guard method == "POST" else { return own + chosen }
        return own + chosen + [
            ("Origin", "http://\(Channel.host)"),
            ("Content-Length", String(request.httpBody?.count ?? 0)),
        ]
    }
}
