import AppKit
import Combine
import WebKit

/// One window with the map page in it. It can show that page only; a pull request the person
/// clicks opens in the browser.
final class MapWindow: NSObject, WKNavigationDelegate {
    static let size = NSSize(width: 1440, height: 900)
    let window: NSWindow
    let webView: WKWebView
    let loader: PageLoader
    private let linkPress = LinkPress()
    private let preferences: SettingsMapPreferences?
    private var preferenceUpdates: AnyCancellable?
    private var windowClose: AnyCancellable?
    private var isClosed = false
    private var isStopping = false
    private var hasCommittedPage = false
    /// How a pull request reaches the browser. Made up in the checks only.
    var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Where the command under a text is copied to. Made up in the checks only.
    var pasteboard = NSPasteboard.general
    private var commandField: CommandField?
    private static let maxCrashes = 3
    private static let crashWindow: TimeInterval = 60
    private var crashes: [Date] = []
    private var serverEnded = false
    /// The text in place of the map, once it has stopped.
    private(set) var notice: String?
    /// The button under that text, if one can help.
    private(set) var button: NSButton?
    private var onButton: (() -> Void)?
    static let stopping = "Stopping the old map…"

    /// `presence` is made up in the checks only.
    init(channel: Channel, presence: Presence? = nil, style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable],
         preferences: SettingsMapPreferences? = nil) {
        self.preferences = preferences
        loader = PageLoader(channel: channel)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()  // Nothing of the page reaches the disk.
        linkPress.watch(configuration.userContentController)
        configuration.userContentController.addScriptMessageHandler(
            MapTheme(), contentWorld: .page, name: MapTheme.name)
        configuration.setURLSchemeHandler(loader, forURLScheme: PageLoader.scheme)
        webView = WKWebView(frame: NSRect(origin: .zero, size: MapWindow.size), configuration: configuration)
        webView.isInspectable = false
        webView.allowsLinkPreview = false  // A preview loads the page of a link inside the app.
        window = NSWindow(contentRect: webView.frame, styleMask: style, backing: .buffered, defer: false)
        super.init()
        if let preferences {
            webView.configuration.userContentController.addScriptMessageHandler(
                MapDetailChoice(preferences), contentWorld: .page, name: MapDetailChoice.name)
            preferences.checkSceneChange = { [weak self] in await self?.checkSceneChange() ?? .clear }
            preferenceUpdates = preferences.updates.sink { [weak self] option in
                switch option {
                case .scene: self?.showScenePreference()
                case .detail: self?.showDetailPreference()
                }
            }
            windowClose = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: window)
                .sink { [weak self] _ in self?.isClosed = true }
        }
        loader.presence = presence ?? PersonAtWindow(window: window)
        webView.navigationDelegate = self
        linkPress.onPressedAndFollowed = { [weak self] in self?.openPressed($0) }
        window.title = "Wolfmux Map"
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.minSize = NSSize(width: 720, height: 480)
    }

    private func showScenePreference() {
        guard !isClosed, !isStopping, !serverEnded, notice == nil else { return }
        load()
    }

    private func checkSceneChange() async -> SettingsMapPreferences.SceneCheck {
        if !hasCommittedPage || isClosed || isStopping || serverEnded || notice != nil { return .clear }
        return await withCheckedContinuation { continuation in
            let check = MapSceneCheck(continuation)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { check.finish(.noAnswer) }
            webView.callAsyncJavaScript("""
                const draft = await window.wolfmuxMapHasUnsentText?.();
                return draft === true ? 'unsentText' : draft === false ? 'clear' : 'noAnswer';
                """, in: nil, in: .page) { result in
                let word = try? result.get() as? String
                check.finish(word.flatMap(SettingsMapPreferences.SceneCheck.init(rawValue:)) ?? .noAnswer)
            }
        }
    }

    func load() {
        guard let preferences, var parts = URLComponents(url: PageLoader.home, resolvingAgainstBaseURL: false) else {
            webView.load(URLRequest(url: PageLoader.home))
            return
        }
        let scene = preferences.value(for: .scene)
        let detail = preferences.value(for: .detail)
        let items = [
            scene == SettingsMapPreferences.Option.scene.defaultValue ? nil : URLQueryItem(name: "theme", value: scene),
            detail == SettingsMapPreferences.Option.detail.defaultValue ? nil : URLQueryItem(name: "detail", value: detail),
        ].compactMap { $0 }
        if !items.isEmpty { parts.queryItems = items }
        webView.load(URLRequest(url: parts.url ?? PageLoader.home))
    }

    private func showDetailPreference() {
        guard let preferences, PageLoader.isOwnPage(webView.url) else { return }
        webView.callAsyncJavaScript("""
            window.wolfmuxMapDetail = choice;
            window.dispatchEvent(new Event('wolfmux-map-detail'));
            """, arguments: ["choice": preferences.value(for: .detail)], in: nil, in: .page)
    }

    /// The person asks for a fresh page. It also helps after a page that kept crashing, but not
    /// after the server has ended: then only a new start of the app does.
    func reload() {
        guard !serverEnded else { return }
        if notice != nil {
            notice = nil
            crashes = []
            window.contentView = webView
        }
        load()
    }

    /// `takeOver` runs when the person presses the button of an end that has one.
    func serverStopped(_ end: ServerEnd, takeOver: @escaping () -> Void = {}) {
        serverEnded = true
        if notice == nil, let title = end.takeOver {
            onButton = takeOver
            button = NSButton(title: title, target: self, action: #selector(pressed(_:)))
            button?.controlSize = .large
            button?.keyEquivalent = "\r"
        } else if notice == nil, let command = end.command {
            let field = CommandField.of(command, pasteboard: pasteboard), copy = NSButton()
            copy.bezelStyle = .rounded
            copy.controlSize = .large
            field.connect(copy)
            commandField = field
            button = copy
        }
        showStopped(end.text)
    }

    @objc private func pressed(_ sender: NSButton) {
        sender.isEnabled = false  // One press, one start.
        onButton?()
    }

    /// Until the page arrives. The old map may take some seconds to stop.
    func showStopping() {
        isStopping = true
        window.contentView = MapWindow.page(MapWindow.stopping, [])
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasCommittedPage = true
        if isStopping {
            isStopping = false
            let scene = webView.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
                .queryItems?.first { $0.name == "theme" }?.value ?? SettingsMapPreferences.Option.scene.defaultValue
            if let preferences, preferences.value(for: .scene) != scene {
                showScenePreference()
                return
            }
        }
        showDetailPreference()
        guard notice == nil, window.contentView !== webView else { return }
        window.contentView = webView
    }

    func showStopped(_ message: String = MapServerProcess.stopped) {
        guard notice == nil else { return }  // The first reason is the one that counts.
        notice = ServerEnd(text: message, command: commandField?.stringValue).whole
        window.contentView = MapWindow.page(message, [commandField, button])
    }

    private static func page(_ message: String, _ below: [NSView?]) -> NSView {
        let text = NSTextField(wrappingLabelWithString: message)
        text.alignment = .center
        text.font = .systemFont(ofSize: 17, weight: .medium)
        let stack = NSStackView(views: [text] + below.compactMap { $0 })
        stack.orientation = .vertical
        stack.spacing = 20
        stack.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -80),
            text.widthAnchor.constraint(lessThanOrEqualToConstant: 560),
        ])
        return view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        if PageLoader.isOwnPage(action.request.url) && action.targetFrame?.isMainFrame == true { return decisionHandler(.allow) }
        decisionHandler(.cancel)
        if PullRequestLink.isFollowed(action), let url = action.request.url { linkPress.follow(url) }
    }

    /// The person's press is asked for last: only a link that would open uses it up.
    private func openPressed(_ url: URL) {
        guard loader.presence?.takePress() == true else { return }
        openInBrowser(url)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard notice == nil else { return }
        hasCommittedPage = false
        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < MapWindow.crashWindow } + [now]
        // A page that crashes its process each time would otherwise reload for ever.
        if crashes.count > MapWindow.maxCrashes { showStopped() } else { load() }
    }
}

/// The detail menu can change this display preference from the Map itself.
@MainActor
private final class MapDetailChoice: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "mapDetailChoice"
    private let preferences: SettingsMapPreferences

    init(_ preferences: SettingsMapPreferences) { self.preferences = preferences }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
        guard message.name == Self.name, OwnPage.sent(message), let choice = message.body as? String else { return ("refused", nil) }
        return (preferences.set(.detail, to: choice) ? "saved" : "refused", nil)
    }
}

/// A web process can fail to answer. The first completion wins and never carries any draft text.
@MainActor
private final class MapSceneCheck {
    private var continuation: CheckedContinuation<SettingsMapPreferences.SceneCheck, Never>?

    init(_ continuation: CheckedContinuation<SettingsMapPreferences.SceneCheck, Never>) { self.continuation = continuation }

    func finish(_ result: SettingsMapPreferences.SceneCheck) {
        continuation?.resume(returning: result)
        continuation = nil
    }
}
