import AppKit
import WebKit

/// The page's channel for a write: it names one act and gets one word back. It brings no text, no path and no
/// signature, and it hears neither the text nor the reason.
@MainActor
final class ActAsk: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "mapAct"
    /// Stays false until mapsec has reviewed this part and the acts on a team. The other acts have their own
    /// switches in mapact.py.
    nonisolated static let teamsAreOn = false
    private static let teamActs = ["team-found", "team-end"]
    private static let secondsToKeep = 600.0

    struct Parts {
        let isEnrolled: () -> Bool
        let switchedOn: () async -> [String]?
        let isBusy: () -> Bool
        /// Whether the person pressed something in the map just now. Each press answers yes once.
        let takePress: () -> Bool
        let chooseFolder: () async -> String?
        let ask: (ActRequest, String?) async -> ActWord
    }

    private let parts: Parts
    private let teamsAreOn: Bool
    private var known: (names: [String], at: Date)?
    private var isAsking = false

    init(parts: Parts, teamsAreOn: Bool = ActAsk.teamsAreOn) {
        self.parts = parts
        self.teamsAreOn = teamsAreOn
    }

    static func listen(on map: MapWindow, acts: ActCommands, sheet: ActSheet) {
        listen(on: map, ActAsk(parts: Parts(
            isEnrolled: { acts.touch.isEnrolled },
            switchedOn: { await Task.detached { try? acts.switchedOn() }.value },
            isBusy: { [weak map] in sheet.isOpen || map?.window.attachedSheet != nil },
            takePress: { [weak map] in map?.loader.presence?.takePress() == true },
            chooseFolder: { [weak map] in await chooseFolder(over: map?.window) },
            ask: { [weak map] request, folder in await sheet.ask(request, folder: folder, over: map?.window) })))
    }

    static func listen(on map: MapWindow, _ handler: ActAsk) {
        map.webView.configuration.userContentController.addScriptMessageHandler(handler, contentWorld: .page, name: name)
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.name == ActAsk.name, OwnPage.sent(message) else { return (ActWord.off.rawValue, nil) }
        if message.body as? String == "on" { return (await usable(), nil) }
        return (await answer(message.body).rawValue, nil)
    }

    /// The acts that can be used now: none without a key.
    private func usable() async -> [String] {
        guard parts.isEnrolled() else { return [] }
        if let known, abs(known.at.timeIntervalSinceNow) < ActAsk.secondsToKeep { return known.names }
        guard let acts = await parts.switchedOn() else { return [] }
        let names = acts.filter { $0 != ActKind.capture.signedName } + (teamsAreOn ? ActAsk.teamActs : [])
        known = (names, Date())
        return names
    }

    private func answer(_ body: Any) async -> ActWord {
        guard let request = ActRequest(body), let act = (body as? [String: Any])?["act"] as? String else { return .refused }
        // Taken before the first wait: two requests at once must not both get past it.
        guard !isAsking, !parts.isBusy() else { return .busy }
        // A script of the page alone must not bring the sheet up, or the folder window, again and again.
        guard parts.takePress() else { return .refused }
        isAsking = true
        defer { isAsking = false }
        guard await usable().contains(act) else { return .off }
        guard request.needsFolder else { return await parts.ask(request, nil) }
        guard let folder = await parts.chooseFolder() else { return .cancelled }
        return await parts.ask(request, folder)
    }

    private static func chooseFolder(over parent: NSWindow?) async -> String? {
        guard let parent else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the project folder of the new team."
        panel.prompt = "Choose"
        return await panel.beginSheetModal(for: parent) == .OK ? panel.url?.path : nil
    }
}
