import AppKit
import WebKit

/// The page's button "Open with Touch ID". The page can ask, and hears how it ended. "open" is no proof:
/// the page still has to collect the right from the server with its own ticket.
@MainActor
final class TerminalAsk: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "askTerminal"

    private let isEnrolled: () -> Bool
    private let ask: (TerminalWish) async -> TerminalSheet.End
    private weak var presence: Presence?

    private init(presence: Presence?, isEnrolled: @escaping () -> Bool, ask: @escaping (TerminalWish) async -> TerminalSheet.End) {
        self.presence = presence
        self.isEnrolled = isEnrolled
        self.ask = ask
    }

    static func listen(on map: MapWindow, commands: TouchCommands) {
        let rights = ServerTerminals(channel: map.loader.channel, dataFolder: commands.dataFolder)
        let sheet = TerminalSheet(rights: rights, signer: { name, stop in
            var key = try TouchKey.load(name, from: commands.keyFolder)
            key.stop = stop
            return key
        })
        let guardian = TerminalGuard(sheet: sheet, rights: rights)
        listen(on: map, isEnrolled: { commands.isEnrolled }, onLock: { sheet.interrupt() }, ask: { [weak map] wish in
            // The guard lives as long as the page can ask.
            defer { withExtendedLifetime(guardian) {} }
            return await sheet.ask(wish, over: map?.window)
        })
    }

    static func listen(on map: MapWindow, isEnrolled: @escaping () -> Bool, onLock: @escaping () -> Void,
                       ask: @escaping (TerminalWish) async -> TerminalSheet.End) {
        map.loader.onLock = onLock
        map.webView.configuration.userContentController.addScriptMessageHandler(
            TerminalAsk(presence: map.loader.presence, isEnrolled: isEnrolled, ask: ask), contentWorld: .page, name: name)
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.name == TerminalAsk.name, OwnPage.sent(message) else { return (reply("failed"), nil) }
        if message.body as? String == "state" { return (reply(isEnrolled() ? "ready" : "setup"), nil) }
        guard let wish = (message.body as? [String: Any]).flatMap(TerminalWish.init) else { return (reply("failed"), nil) }
        return (await answer(wish), nil)
    }

    private func answer(_ wish: TerminalWish) async -> [String: String] {
        guard isEnrolled() else { return reply("setup", "Set up Touch ID in the app's Settings first.") }
        guard presence?.takePress() == true else { return reply("failed", "Press the button again.") }
        switch await ask(wish) {
        case .open:
            presence?.allowOneOpening()  // The touch was slower than a press lasts, and is the act for this opening.
            return reply("open")
        case .cancelled: return reply("cancelled")
        case .failed(let text): return reply("failed", text)
        case .setup(let text): return reply("setup", text)
        }
    }

    private func reply(_ state: String, _ text: String = "") -> [String: String] { ["state": state, "text": text] }
}
