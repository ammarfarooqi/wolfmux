import AppKit
import WebKit

/// One window with the map page in it. It can show that page only.
final class MapWindow: NSObject, WKNavigationDelegate {
    static let size = NSSize(width: 1440, height: 900)
    let window: NSWindow
    let webView: WKWebView
    let loader: PageLoader
    private static let maxCrashes = 3
    private static let crashWindow: TimeInterval = 60
    private var crashes: [Date] = []
    private var serverEnded = false
    /// The text in place of the map, once it has stopped.
    private(set) var notice: String?

    /// `presence` is made up in the checks only.
    init(channel: Channel, presence: Presence? = nil, style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]) {
        loader = PageLoader(channel: channel)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()  // Nothing of the page reaches the disk.
        configuration.setURLSchemeHandler(loader, forURLScheme: PageLoader.scheme)
        webView = WKWebView(frame: NSRect(origin: .zero, size: MapWindow.size), configuration: configuration)
        webView.isInspectable = false
        window = NSWindow(contentRect: webView.frame, styleMask: style, backing: .buffered, defer: false)
        super.init()
        loader.presence = presence ?? PersonAtWindow(window: window)
        webView.navigationDelegate = self
        window.title = "Wolfmux Map"
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.collectionBehavior = .fullScreenPrimary
        window.minSize = NSSize(width: 720, height: 480)
    }

    func load() {
        webView.load(URLRequest(url: PageLoader.home))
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

    func serverStopped(_ message: String) {
        serverEnded = true
        showStopped(message)
    }

    func showStopped(_ message: String = MapServerProcess.stopped) {
        guard notice == nil else { return }  // The first reason is the one that counts.
        notice = message
        let text = NSTextField(wrappingLabelWithString: message)
        text.alignment = .center
        text.font = .systemFont(ofSize: 17, weight: .medium)
        text.translatesAutoresizingMaskIntoConstraints = false
        let view = NSView()
        view.addSubview(text)
        NSLayoutConstraint.activate([
            text.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            text.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            text.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -80),
        ])
        window.contentView = view
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
        decisionHandler(PageLoader.isOwnPage(action.request.url) && action.targetFrame?.isMainFrame == true ? .allow : .cancel)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard notice == nil else { return }
        let now = Date()
        crashes = crashes.filter { now.timeIntervalSince($0) < MapWindow.crashWindow } + [now]
        // A page that crashes its process each time would otherwise reload for ever.
        if crashes.count > MapWindow.maxCrashes { showStopped() } else { load() }
    }
}
