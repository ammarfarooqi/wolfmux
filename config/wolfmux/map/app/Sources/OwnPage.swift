import WebKit

/// Whether a message to the app comes from the map's own page and not from a frame in it.
@MainActor
enum OwnPage {
    private static let port = 0  // What WebKit says for an address without a port.

    static func sent(_ message: WKScriptMessage) -> Bool {
        let frame = message.frameInfo, origin = frame.securityOrigin
        return frame.isMainFrame && PageLoader.isOwnPage(frame.request.url)
            && origin.`protocol` == PageLoader.scheme && origin.host == PageLoader.home.host && origin.port == port
    }
}
