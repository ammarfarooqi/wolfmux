import AppKit
import CryptoKit
import WebKit

private struct CaptureActFixture: Decodable {
    struct Review: Decodable {
        let recipient: CaptureRecipient
        let line: String
        let note: String
    }
    let nativeCapture: Review
}

/// One request through the sheet with a teamctl of the test and a software key, step by step.
/// Steps: picture, tick:<role>, end, confirm, no-finger, close, other.
func checkAct(home: String, keyFile: String, picture: String, request: String, steps: [String]) -> Never {
    Task { @MainActor in
        do {
            setvbuf(stdout, nil, _IONBF, 0)
            guard home != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
            guard let touch = TouchCommands(server: .installed(home: home)) else { fail("no teamctl") }
            let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: keyFile, encoding: .utf8))
            let data = Data(request.utf8)
            let wanted: ActRequest?
            if let fixture = try? JSONDecoder().decode(CaptureActFixture.self, from: data).nativeCapture {
                let draft = CaptureDraft(recipient: fixture.recipient, line: fixture.line, note: fixture.note)
                wanted = draft.review().flatMap { ActRequest(capture: $0) }
            } else {
                wanted = ActRequest(try JSONSerialization.jsonObject(with: data))
            }
            guard let wanted else {
                print("not a request")
                exit(0)
            }
            let finger = Finger()
            var commands = ActCommands(touch: touch)
            if steps.contains("quit-running") { commands.captureSendSeconds = 2 }
            let sheet = ActSheet(commands: commands) { question, kind, reason in
                print("prompt \(reason)")
                if finger.isMissing { throw TouchProblem("No touch was accepted.") }
                if finger.isSlow { Thread.sleep(forTimeInterval: 0.1) }
                return try key.signature(for: question.message(kind)).derRepresentation
            }
            let word = Task { await sheet.ask(wanted, folder: wanted.needsFolder ? "/made/up" : nil, over: nil) }
            for _ in 0..<200 where !sheet.isOpen { try await Task.sleep(nanoseconds: 10_000_000) }
            try await settle(sheet)
            for step in steps {
                try await take(step, sheet, wanted, finger, picture)
                try await settle(sheet)
            }
            print("status \(sheet.status.debugDescription)")
            if sheet.isOpen { sheet.close(nil) }
            print("word \(await word.value.rawValue)")
            exit(0)
        } catch { fail("\(error)") }
    }
    NSApplication.shared.run()
    exit(1)
}

private final class Finger: @unchecked Sendable {
    var isMissing = false
    var isSlow = false
}

@MainActor private func take(_ step: String, _ sheet: ActSheet, _ request: ActRequest, _ finger: Finger, _ picture: String) async throws {
    let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
    switch parts[0] {
    case "picture": try savePicture(of: sheet.window, to: picture)
    case "tick":
        guard let box = sheet.shownTicks.first(where: { $0.identifier?.rawValue == parts[1] }) else { fail("no tick for \(parts[1])") }
        box.performClick(nil)
    case "end": sheet.scrollToEnd()
    case "confirm", "no-finger":
        finger.isMissing = step == "no-finger"
        sheet.confirm(nil)
        if sheet.state == .sending, sheet.canClose { fail("it can be closed while the act runs") }
    case "close": sheet.close(nil)
    case "quit":
        guard sheet.state == .waiting, sheet.prepareCaptureForQuit() else { fail("Quit did not cancel the capture") }
    case "quit-signing":
        finger.isSlow = true
        sheet.confirm(nil)
        guard sheet.state == .signing, sheet.prepareCaptureForQuit() else { fail("Quit did not cancel the pending touch") }
        try await Task.sleep(nanoseconds: 300_000_000)
    case "quit-running":
        sheet.confirm(nil)
        for _ in 0..<100 where sheet.state == .signing { try await Task.sleep(nanoseconds: 10_000_000) }
        guard sheet.state == .sending, !sheet.canClose, !sheet.prepareCaptureForQuit(),
              sheet.status.contains("sending this capture with teamctl") else { fail("Quit did not explain the running send") }
        print("quit deferred while teamctl runs")
    case "other":
        let before = (sheet.shownText, sheet.shownCode, sheet.state)
        let word = await sheet.ask(request, folder: nil, over: nil)
        guard word == .busy, before == (sheet.shownText, sheet.shownCode, sheet.state) else { fail("another request changed the sheet") }
        print("other busy")
    default: fail("no step \(step)")
    }
}

/// Waits until the sheet rests, and says what it shows. The button may not work in its first second.
@MainActor private func settle(_ sheet: ActSheet) async throws {
    var wasHeld = true
    for _ in 0..<1200 where sheet.state == .reading || sheet.state == .signing || sheet.state == .sending {
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    guard sheet.state == .waiting else { return print("state \(sheet.state)") }
    let code = sheet.shownCode
    wasHeld = !sheet.canConfirm
    for _ in 0..<40 where !sheet.canConfirm { try await Task.sleep(nanoseconds: 50_000_000) }
    let ticks = sheet.shownTicks.map { "\($0.identifier?.rawValue ?? "?")=\($0.state == .on ? 1 : 0)" }.joined(separator: " ")
    print("state waiting code \(code) held \(wasHeld) ready \(sheet.canConfirm) ticks [\(ticks)] text \(sheet.shownText.debugDescription)")
}

/// The page's channel for a write: what it lets through, and that two requests at once show one sheet.
@MainActor
func checkActAsk(on map: MapWindow) async throws {
    var isEnrolled = false, isBusy = false, folder: String?, asked: [String] = []
    var hold: CheckedContinuation<Void, Never>?
    var holds = false, isPressed = false
    let parts = ActAsk.Parts(
        isEnrolled: { isEnrolled }, switchedOn: { ["example-note", "capture-send"] }, isBusy: { isBusy },
        takePress: { defer { isPressed = false }; return isPressed }, chooseFolder: { folder },
        ask: { request, folder in
            asked.append(request.given(people: [], folder: folder) ?? "none")
            if holds { await withCheckedContinuation { hold = $0 } }
            return .done
        })
    ActAsk.listen(on: map, ActAsk(parts: parts, teamsAreOn: true))
    func send(_ body: Any) async throws -> String {
        let said = try await map.webView.callAsyncJavaScript(
            "return JSON.stringify(await window.webkit.messageHandlers.mapAct.postMessage(body))", arguments: ["body": body], contentWorld: .page)
        return said as? String ?? "nothing"
    }
    func expect(_ body: Any, _ wanted: String, asks: Int, pressed: Bool = true, _ what: String) async throws {
        isPressed = pressed
        let said = try await send(body)
        if said != wanted || asked.count != asks { fail("\(what): \(said), asked \(asked)") }
    }
    let note: [String: Any] = ["act": "example-note", "project": "p", "team": "garden", "wish": ["note": "x"]]
    try await expect("on", "[]", asks: 0, "without a key")
    try await expect(note, "\"off\"", asks: 0, "an act without a key")
    isEnrolled = true
    try await expect("on", "[\"example-note\",\"team-found\",\"team-end\"]", asks: 0, "with a key")
    try await expect(note.merging(["act": "capture-send"]) { $1 }, "\"refused\"", asks: 0, "native capture from the page")
    try await expect(note, "\"done\"", asks: 1, "an act")
    try await expect(note, "\"refused\"", asks: 1, pressed: false, "an act without a press")
    isPressed = true
    guard try await send(note) == "\"done\"", try await send(note) == "\"refused\"", asked.count == 2 else { fail("one press opened two sheets") }
    asked.removeLast()
    try await expect(note.merging(["act": "task-close"]) { $1 }, "\"off\"", asks: 1, "an act that is off")
    for (what, change) in [("a text", ["text": "x"]), ("a folder", ["folder": "/"]), ("a number for a team", ["team": 1]),
                           ("no project", ["project": NSNull()]), ("an act with a space", ["act": "example-note x"]),
                           ("a list for a wish", ["wish": ["x"]])] as [(String, [String: Any])] {
        try await expect(note.merging(change) { $1 }, "\"refused\"", asks: 1, what)
    }
    try await expect(["act": "example-note"], "\"refused\"", asks: 1, "a part is missing")
    try await expect(note.merging(["wish": ["note": String(repeating: "x", count: 65536)]]) { $1 }, "\"refused\"", asks: 1, "a long wish")
    let team: [String: Any] = ["act": "team-found", "project": NSNull(), "team": "roses", "wish": ["purpose": "Grow"]]
    folder = "/made/up"
    try await expect(team, "\"refused\"", asks: 1, pressed: false, "a folder window without a press")
    folder = nil
    try await expect(team, "\"cancelled\"", asks: 1, "no folder chosen")
    try await expect(team.merging(["wish": ["purpose": "x", "folder": "/"]]) { $1 }, "\"refused\"", asks: 1, "a folder of the page")
    folder = "/made/up"
    try await expect(team, "\"done\"", asks: 2, "a chosen folder")
    guard asked.last == #"{"folder":"\/made\/up","purpose":"Grow","team":"roses"}"# else { fail("asked \(asked)") }
    isBusy = true
    try await expect(note, "\"busy\"", asks: 2, "while a sheet is open")
    isBusy = false
    holds = true
    isPressed = true
    let first = Task { try await send(note) }
    for _ in 0..<100 where hold == nil { try await Task.sleep(nanoseconds: 20_000_000) }
    try await expect(note, "\"busy\"", asks: 3, "a second request at once")
    hold?.resume()
    let word = try await first.value
    guard word == "\"done\"" else { fail("the first request: \(word)") }
    let frame = try await map.webView.callAsyncJavaScript("""
        const frame = document.createElement('iframe');
        document.body.append(frame);
        try { const app = frame.contentWindow.webkit?.messageHandlers?.mapAct; return app ? await app.postMessage('on') : 'off'; }
        catch { return 'off'; } finally { frame.remove(); }
        """, contentWorld: .page)
    guard frame as? String == "off" else { fail("a frame can use the channel") }
    guard !ActAsk.teamsAreOn else { fail("the acts on a team are on before their review") }
    print("the page can only name an act")
}
