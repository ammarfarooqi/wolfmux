import AppKit
import CryptoKit
import WebKit

// One touch for one agent's terminal. The key is a software key and the prompt is made up:
// nothing here asks for a finger.

/// In place of the map server: it answers with the question of the test and keeps what the app sends.
private final class MadeUpTerminals: TerminalRights, @unchecked Sendable {
    var question: TouchQuestion?
    var refusal: TerminalProblem?
    var answerRefusal: TerminalProblem?
    private(set) var asked = [TerminalWish]()
    private(set) var signatures = [Data]()
    private(set) var ends = 0

    func question(for wish: TerminalWish) async throws -> TouchQuestion {
        asked.append(wish)
        if let refusal { throw refusal }
        guard let question else { throw TerminalProblem("no question") }
        return question
    }

    func answer(_ id: String, signature: Data) async throws {
        if let answerRefusal { throw answerRefusal }
        signatures.append(signature)
    }

    func end() async { ends += 1 }
}

/// A prompt that can stay open until the check, or the app, ends it.
private final class MadeUpFinger: AnswerSigner, @unchecked Sendable {
    let key: P256.Signing.PrivateKey
    var holds = false
    var stop: TouchStop?
    private(set) var reasons = [String]()
    private(set) var isPromptOpen = false
    private(set) var wasStopped = false
    private var isTouched = false

    init(key: P256.Signing.PrivateKey) { self.key = key }

    func touch() { isTouched = true }

    func sign(_ message: Data, reason: String) throws -> Data {
        reasons.append(reason)
        isTouched = false
        isPromptOpen = true
        defer { isPromptOpen = false }
        while holds, !isTouched {
            if stop?.isStopped == true {
                wasStopped = true
                throw TouchProblem("No touch was accepted.")
            }
            usleep(10_000)
        }
        return try key.signature(for: message).derRepresentation
    }
}

private func expect(_ holds: Bool, _ what: String) { if !holds { fail(what) } }

@MainActor private func wait(for what: String, _ holds: () -> Bool) async throws {
    for _ in 0..<400 where !holds() { try await Task.sleep(for: .milliseconds(25)) }
    expect(holds(), "never: \(what)")
}

/// `folder` holds a question of touch.py for made/map/reader to read, the key for it, and gets the signature.
func checkTerminalTouch(folder: String) -> Never {
    Task { @MainActor in
        do {
            try await TerminalTouchChecks(folder: URL(fileURLWithPath: folder)).run()
            exit(0)
        } catch { fail("\(error)") }
    }
    NSApplication.shared.run()
    exit(1)
}

@MainActor
private final class TerminalTouchChecks {
    private let folder: URL
    private let rights = MadeUpTerminals()
    private let finger: MadeUpFinger
    private var isScreenOpen = true
    private let sheet: TerminalSheet
    private let wish: TerminalWish

    init(folder: URL) throws {
        self.folder = folder
        let pem = try String(contentsOf: folder.appendingPathComponent("key.pem"), encoding: .utf8)
        let finger = MadeUpFinger(key: try P256.Signing.PrivateKey(pemRepresentation: pem))
        self.finger = finger
        guard let wish = TerminalWish(TerminalTouchChecks.words()) else { fail("a good request is refused") }
        self.wish = wish
        rights.question = try TouchQuestion.read(
            Data(contentsOf: folder.appendingPathComponent("question.json")), dataFolder: folder.path)
        sheet = TerminalSheet(rights: rights, signer: { _, stop in
            finger.stop = stop
            return finger
        })
        sheet.isScreenOpen = { [weak self] in self?.isScreenOpen ?? false }
    }

    static func words(_ changes: [String: Any] = [:]) -> [String: Any] {
        ["project": "made", "team": "map", "role": "reader", "access": "read",
         "ticket": String(repeating: "t", count: 43)].merging(changes) { $1 }
    }

    func run() async throws {
        checkWishes()
        try await checkOneTouch()
        try await checkCancel()
        try await checkInterruptions()
        try await checkLockedScreen()
        try await checkOtherQuestions()
        try await checkRefusals()
        print("terminal touch: all checks passed")
    }

    private func checkWishes() {
        for bad: [String: Any] in [["access": "write"], ["ticket": "short"], ["role": ""], ["role": 5], ["text": "more"],
                                   ["ticket": String(repeating: "/", count: 43)]] {
            expect(TerminalWish(TerminalTouchChecks.words(bad)) == nil, "the request with \(bad) is taken")
        }
        var less = TerminalTouchChecks.words()
        less["access"] = nil
        expect(TerminalWish(less) == nil, "a request without its access is taken")
    }

    private func ask() -> Task<TerminalSheet.End, Never> { Task { await sheet.ask(wish, over: nil) } }

    private func checkOneTouch() async throws {
        let asking = ask()
        try await wait(for: "the sheet") { sheet.state == .waiting }
        expect(!sheet.canConfirm, "the button works before anybody can have read the sheet")
        sheet.confirm(nil)
        expect(finger.reasons.isEmpty, "a click that came too early raised a prompt")
        expect(sheet.shownText.contains("reader") && sheet.shownText.contains("made"), "the sheet names no agent")
        expect(sheet.shownCode == rights.question?.code, "the sheet shows another code")
        let second = await sheet.ask(wish, over: nil)
        if case .failed = second {} else { fail("two questions at once: \(second)") }
        try savePicture()
        try await wait(for: "the button") { sheet.canConfirm }
        sheet.confirm(nil)
        sheet.confirm(nil)
        let end = await asking.value
        expect(end == .open, "one touch: \(end)")
        expect(finger.reasons == ["open the terminal of reader to read. Code \(rights.question?.code ?? "")"],
               "the prompt says \(finger.reasons)")
        expect(rights.signatures.count == 1 && sheet.state == .closed, "the signature did not go once")
        try rights.signatures[0].base64EncodedString().write(
            to: folder.appendingPathComponent("signature"), atomically: true, encoding: .utf8)
    }

    private func checkCancel() async throws {
        let asking = ask()
        try await wait(for: "the button") { sheet.canConfirm }
        sheet.cancel(nil)
        let end = await asking.value
        expect(end == .cancelled && finger.reasons.count == 1 && rights.signatures.count == 1, "Not Now: \(end)")

        let touching = try await askUntilPrompt()
        sheet.cancel(nil)
        let late = await touching.value
        expect(late == .cancelled && finger.wasStopped && rights.signatures.count == 1, "Not Now during the prompt: \(late)")
        finger.holds = false
    }

    private func askUntilPrompt() async throws -> Task<TerminalSheet.End, Never> {
        finger.holds = true
        let asking = ask()
        try await wait(for: "the button") { sheet.canConfirm }
        sheet.confirm(nil)
        try await wait(for: "the prompt") { finger.isPromptOpen }
        return asking
    }

    /// Lock on the page, a locked screen, sleep: the prompt goes, the sheet goes, nothing is sent.
    private func checkInterruptions() async throws {
        let touching = try await askUntilPrompt()
        sheet.interrupt()
        let end = await touching.value
        try await wait(for: "the end of the prompt") { !finger.isPromptOpen }
        expect(end == .cancelled && sheet.state == .closed && rights.signatures.count == 1, "Lock during the prompt: \(end)")

        finger.holds = false
        let reading = ask()
        try await wait(for: "the sheet") { sheet.state == .waiting }
        sheet.interrupt()
        let early = await reading.value
        expect(early == .cancelled && rights.signatures.count == 1, "Lock before the touch: \(early)")

        // Centers of this check only. In the real ones every program on this Mac would hear of a lock.
        let screen = NotificationCenter(), workspace = NotificationCenter(), app = NotificationCenter()
        let guardian = TerminalGuard(sheet: sheet, rights: rights, screen: screen, workspace: workspace, app: app)
        let events = TerminalGuard.screenEvents.map { (screen, $0) } + TerminalGuard.workspaceEvents.map { (workspace, $0) }
            + TerminalGuard.appEvents.map { (app, $0) }
        for (center, name) in events {
            let before = rights.ends
            let open = ask()
            try await wait(for: "the sheet") { sheet.state == .waiting }
            center.post(name: name, object: nil)
            let left = await open.value
            try await wait(for: "the end of the right after \(name.rawValue)") { rights.ends == before + 1 }
            expect(left == .cancelled && sheet.state == .closed, "\(name.rawValue): \(left)")
        }
        withExtendedLifetime(guardian) {}
    }

    private func checkLockedScreen() async throws {
        let touching = try await askUntilPrompt()
        isScreenOpen = false
        finger.touch()
        let end = await touching.value
        expect(end == .cancelled && rights.signatures.count == 1, "a touch on a locked Mac was sent: \(end)")
        isScreenOpen = true
        finger.holds = false
    }

    /// The server's question must be the one the owner asked for.
    private func checkOtherQuestions() async throws {
        for change: [String: Any] in [["role": "lead"], ["project": "other"], ["access": "type"]] {
            guard let other = TerminalWish(TerminalTouchChecks.words(change)) else { fail("a good request is refused") }
            let end = await sheet.ask(other, over: nil)
            if case .failed = end {} else { fail("a question for something else was shown: \(end)") }
        }
        expect(finger.reasons.count == 4 && rights.signatures.count == 1, "a question for something else was signed")
    }

    private func checkRefusals() async throws {
        rights.refusal = TerminalProblem("This screen is private.", code: "private")
        let isPrivate = await sheet.ask(wish, over: nil)
        expect(isPrivate == .failed("This screen is private."), "a private screen: \(isPrivate)")
        rights.refusal = TerminalProblem("Set up Touch ID first.", code: "setup")
        let setup = await sheet.ask(wish, over: nil)
        expect(setup == .setup("Set up Touch ID first."), "no key: \(setup)")
        rights.refusal = nil
        rights.answerRefusal = TerminalProblem("The terminal stays closed.")
        let asking = ask()
        try await wait(for: "the button") { sheet.canConfirm }
        sheet.confirm(nil)
        let end = await asking.value
        expect(end == .failed("The terminal stays closed.") && sheet.state == .closed, "a refused signature: \(end)")
    }

    private func savePicture() throws {
        guard let view = sheet.window.contentView else { fail("no sheet") }
        view.layoutSubtreeIfNeeded()
        guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail("no picture") }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            NSColor.windowBackgroundColor.setFill()
            view.bounds.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("sheet.png"))
    }
}

/// The page's button, from the real page of the hidden window, and the Lock that the page sends.
@MainActor
func checkTerminalAsk(on map: MapWindow, _ presence: MadeUpPresence) async throws {
    var isEnrolled = false, wishes = [TerminalWish](), end = TerminalSheet.End.open, locks = 0
    TerminalAsk.listen(on: map, isEnrolled: { isEnrolled }, onLock: { locks += 1 }, ask: {
        wishes.append($0)
        return end
    })
    let script = """
        try { return JSON.stringify(await window.webkit.messageHandlers.askTerminal.postMessage(body), ['state', 'text']); }
        catch (error) { return 'threw ' + error; }
        """
    func ask(_ body: Any) async throws -> String {
        try await map.webView.callAsyncJavaScript(script, arguments: ["body": body], contentWorld: .page) as? String ?? "nothing"
    }
    func reply(_ body: Any, _ wanted: String, asked: Int, _ what: String) async throws {
        let answer = try await ask(body)
        expect(answer.contains("\"state\":\"\(wanted)\"") && wishes.count == asked, "\(what): \(answer), asked \(wishes.count)")
    }
    let words: [String: Any] = ["project": "made", "team": "map", "role": "reader", "access": "type",
                                "ticket": String(repeating: "t", count: 43)]
    try await reply("state", "setup", asked: 0, "without a key")
    presence.isPressed = true
    try await reply(words, "setup", asked: 0, "a press without a key")
    isEnrolled = true
    presence.isPressed = false
    try await reply("state", "ready", asked: 0, "with a key")
    try await reply(words, "failed", asked: 0, "a script without a press")
    presence.isPressed = true
    try await reply(words.merging(["text": "Touch now"]) { $1 }, "failed", asked: 0, "a page that brings its own text")
    presence.isPressed = true
    try await reply(words, "open", asked: 1, "a press")
    expect(presence.takeOpening(), "the touch does not count as the act for its opening")
    try await reply(words, "failed", asked: 1, "a second question on the same press")
    end = .cancelled
    presence.isPressed = true
    try await reply(words, "cancelled", asked: 2, "a cancel")
    expect(!presence.takeOpening(), "a cancel counts as an act")
    expect(locks == 0, "a Lock without a Lock")
    for (count, path) in ["lock", "off"].enumerated() {
        _ = try await map.webView.callAsyncJavaScript(
            "await fetch('/api/term/' + path, { method: 'POST', body: '{}' }); return ''",
            arguments: ["path": path], contentWorld: .page)
        expect(locks == count + 1, "the app did not hear \(path) of the page")
    }
    print("the page can only ask for a terminal")
}
