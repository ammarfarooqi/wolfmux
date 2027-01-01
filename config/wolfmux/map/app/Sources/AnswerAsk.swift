import WebKit

/// The page's two questions about a prepared list: can a touch confirm it here, and please show it. The page
/// gives no list, no text and no answer. What the sheet shows comes from teamctl, and only the finger sends it.
@MainActor
final class AnswerAsk: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "confirmAnswers"

    enum Question: String { case state, open }
    /// `setup`: this Mac has no key yet that teamctl accepts, so only the word in a terminal works.
    enum Reply: String { case ready, setup, failed }

    private let isEnrolled: () -> Bool
    /// Told whether a press of the person came before it.
    private let open: (Bool) -> Void
    private weak var presence: Presence?

    init(presence: Presence?, isEnrolled: @escaping () -> Bool, open: @escaping (Bool) -> Void) {
        self.presence = presence
        self.isEnrolled = isEnrolled
        self.open = open
    }

    static func listen(on map: MapWindow, isEnrolled: @escaping () -> Bool, open: @escaping (Bool) -> Void) {
        map.webView.configuration.userContentController.addScriptMessageHandler(
            AnswerAsk(presence: map.loader.presence, isEnrolled: isEnrolled, open: open), contentWorld: .page, name: name)
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.name == AnswerAsk.name, OwnPage.sent(message),
              let question = (message.body as? String).flatMap(Question.init(rawValue:)) else {
            return (Reply.failed.rawValue, nil)
        }
        return (answer(question).rawValue, nil)
    }

    private func answer(_ question: Question) -> Reply {
        guard isEnrolled() else { return .setup }
        if question == .open { open(presence?.takePress() == true) }
        return .ready
    }
}
