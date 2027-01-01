import WebKit

/// The page's one question to the app: may the person turn typing on now? The page can only ask. It gives no
/// words, no name and no answer, and hears one word back; the right itself goes from the app to the server.
@MainActor
final class TypingAsk: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "askTyping"

    enum Reply: String { case on, cancelled, failed }

    private let typing: TypingSwitch
    private weak var presence: Presence?

    init(typing: TypingSwitch, presence: Presence?) {
        self.typing = typing
        self.presence = presence
    }

    /// `typing` is the switch of the settings too, so that there is never a second prompt.
    static func listen(on map: MapWindow, typing: TypingSwitch) {
        map.webView.configuration.userContentController.addScriptMessageHandler(
            TypingAsk(typing: typing, presence: map.loader.presence), contentWorld: .page, name: name)
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.name == TypingAsk.name, message.body is NSNull, OwnPage.sent(message) else {
            return (Reply.failed.rawValue, nil)
        }
        return (await answer().rawValue, nil)
    }

    func answer() async -> Reply {
        guard presence?.takePress() == true else { return .failed }
        switch await typing.turnOnFromMap() {
        case .wasOn: return .on
        case .proven:
            presence?.allowOneOpening()
            return .on
        case .cancelled: return .cancelled
        case .failed: return .failed
        }
    }
}
