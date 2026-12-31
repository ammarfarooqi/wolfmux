import AppKit
import LocalAuthentication
import WebKit

// The page's question to the app: may the person turn typing on now? The prompt is made up here.

/// Counts the prompts, and can hold one open.
@MainActor
private final class MadeUpRight: TypingRight {
    var now = TypingState()
    var refusal: LAError.Code?
    var holds = false
    var readTakes: Duration?
    private(set) var prompts = 0
    private var held: CheckedContinuation<Void, Never>?

    var isPromptOpen: Bool { held != nil }

    func state() async throws -> TypingState {
        let read = now
        if let readTakes { try await Task.sleep(for: readTakes) }
        return read
    }

    func turnOn() async throws -> TypingState {
        prompts += 1
        if holds { await withCheckedContinuation { held = $0 } }
        if let refusal { throw SystemProof.problem(for: LAError(refusal)) }
        now = TypingState(since: Date())
        return now
    }

    func turnOff() async throws -> TypingState {
        now = TypingState()
        return now
    }

    func answerPrompt() {
        held?.resume()
        held = nil
    }
}

private let askTheApp = """
try { return await window.webkit.messageHandlers.[name].postMessage(body); } catch (error) { return 'threw ' + error; }
"""

private let askFromFrame = """
const frame = document.createElement('iframe');
document.body.append(frame);
try {
  const app = frame.contentWindow.webkit?.messageHandlers?.[name];
  return app ? await app.postMessage(null) : 'nothing there';
} catch (error) { return 'threw ' + error; } finally { frame.remove(); }
"""

private let openAndType = """
const send = async (path) => {
  const reply = await fetch(path, { method: 'POST', body: '{}', headers: {
    'Content-Type': 'application/json', 'X-Map-Term': 'made-up-right' } });
  return (await reply.json()).person;
};
return [await send('/api/term/0123456789abcdef/in'), await send('/api/term/open'), await send('/api/term/open')].join(' ');
"""

/// Asked from the real page of the hidden window.
@MainActor
func checkAsk(on map: MapWindow, _ presence: MadeUpPresence) async throws {
    let right = MadeUpRight()
    let typing = TypingSwitch(right: right)
    TypingAsk.listen(on: map, typing: typing)
    func run(_ script: String, _ arguments: [String: Any] = [:]) async throws -> String {
        try await map.webView.callAsyncJavaScript(script, arguments: arguments, contentWorld: .page) as? String ?? "nothing"
    }
    func ask(_ body: Any = NSNull()) async throws -> String { try await run(askTheApp, ["name": TypingAsk.name, "body": body]) }
    func expect(_ answer: String, _ wanted: String, prompts: Int, _ what: String) {
        if answer != wanted || right.prompts != prompts { fail("\(what): \(answer), \(right.prompts) prompts") }
    }

    expect(try await ask(), "failed", prompts: 0, "a script without a press")
    presence.isPressed = true
    expect(try await ask("yes"), "failed", prompts: 0, "a question with words in it")
    expect(try await ask(["on": true]), "failed", prompts: 0, "a question that brings its own answer")
    let framed = try await run(askFromFrame, ["name": TypingAsk.name])
    if framed == "on" || right.prompts != 0 { fail("another frame: \(framed)") }

    presence.isPressed = true
    right.refusal = .userCancel
    expect(try await ask(), "cancelled", prompts: 1, "a cancel")
    expect(try await ask(), "failed", prompts: 1, "a second question on the same press")
    right.refusal = .authenticationFailed
    presence.isPressed = true
    expect(try await ask(), "failed", prompts: 2, "a wrong finger")
    presence.isActing = false
    if try await run(openAndType) != "false false false" { fail("a refused proof counts as an act") }

    // Slower than an act lasts: the proof itself is the act, for one opening.
    right.refusal = nil
    presence.isPressed = true
    expect(try await ask(), "on", prompts: 3, "a yes")
    if !typing.isOn { fail("the settings do not show the yes of the map") }
    let after = try await run(openAndType)
    if after != "false true false" { fail("after a slow proof: \(after)") }

    presence.isPressed = true
    expect(try await ask(), "on", prompts: 3, "a press while it is on")
    if try await run(openAndType) != "false false false" { fail("a press without a proof counts as one") }

    // The server has turned it off, and the app does not know yet.
    right.now = TypingState()
    presence.isPressed = true
    expect(try await ask(), "on", prompts: 4, "a press after the server turned it off")
    _ = presence.takeOpening()

    // A yes, and then the Mac is locked: the opening is refused, and nothing of the yes is left after the unlock.
    right.now = TypingState()
    presence.isPressed = true
    expect(try await ask(), "on", prompts: 5, "a yes before the lock")
    presence.isScreenOpen = false
    _ = try await run(openAndType)
    presence.isScreenOpen = true
    if try await run(openAndType) != "false false false" { fail("a yes outlives a locked screen") }

    // The settings only read the state: a press does not wait and is not refused, and the old state does not win.
    right.now = TypingState()
    right.readTakes = .milliseconds(300)
    let reading = Task { await typing.refresh() }
    try await Task.sleep(for: .milliseconds(100))
    right.readTakes = nil
    presence.isPressed = true
    expect(try await ask(), "on", prompts: 6, "a press while the settings read")
    await reading.value
    if !typing.isOn { fail("an old state won over the yes") }
    _ = presence.takeOpening()

    try await checkOnePrompt(right, typing, presence, ask: { try await ask() })
    presence.isActing = true
    presence.isPressed = false
    print("the page can only ask")
}

/// The page's button for a prepared list. The page hears whether a touch can be used, and never decides anything.
@MainActor
func checkAnswerAsk(on map: MapWindow, _ presence: MadeUpPresence) async throws {
    var isEnrolled = false, openings: [Bool] = []
    AnswerAsk.listen(on: map, isEnrolled: { isEnrolled }, open: { openings.append($0) })
    func run(_ script: String, _ body: Any = NSNull()) async throws -> String {
        try await map.webView.callAsyncJavaScript(
            script, arguments: ["name": AnswerAsk.name, "body": body], contentWorld: .page) as? String ?? "nothing"
    }
    func expect(_ body: Any, _ wanted: String, _ opened: [Bool], _ what: String) async throws {
        let answer = try await run(askTheApp, body)
        if answer != wanted || openings != opened { fail("\(what): \(answer), opened \(openings)") }
    }
    try await expect("state", "setup", [], "without a key")
    try await expect("open", "setup", [], "open without a key")
    isEnrolled = true
    try await expect("state", "ready", [], "with a key")
    try await expect(["open": "a list"], "failed", [], "a question that brings a list")
    try await expect("answer", "failed", [], "a word the app does not know")
    if try await run(askFromFrame) == "ready" { fail("another frame may ask for the list") }
    presence.isPressed = true
    try await expect("open", "ready", [true], "a press")
    try await expect("open", "ready", [true, false], "a script without a press")
    print("the page can only ask for the list")
}

/// The settings and the map at the same time: one prompt, in either order.
@MainActor
private func checkOnePrompt(_ right: MadeUpRight, _ typing: TypingSwitch, _ presence: MadeUpPresence,
                            ask: @escaping @MainActor () async throws -> String) async throws {
    func promptOpens() async throws {
        for _ in 0..<200 where !right.isPromptOpen { try await Task.sleep(for: .milliseconds(25)) }
        if !right.isPromptOpen { fail("no prompt") }
    }
    await typing.set(false)
    right.holds = true
    let before = right.prompts

    let settings = Task { await typing.set(true) }
    try await promptOpens()
    presence.isPressed = true
    let refused = try await ask()
    if refused != "failed" || right.prompts != before + 1 { fail("a press during the prompt of the settings: \(refused)") }
    right.answerPrompt()
    await settings.value
    if !typing.isOn || presence.takeOpening() { fail("the yes in the settings opened something in the map") }

    await typing.set(false)
    presence.isPressed = true
    let first = Task { try await ask() }
    try await promptOpens()
    presence.isPressed = true
    let second = try await ask()
    await typing.set(true)
    if second != "failed" || right.prompts != before + 2 { fail("two prompts at once: \(second), \(right.prompts - before)") }
    right.answerPrompt()
    let answer = try await first.value
    if answer != "on" || right.prompts != before + 2 { fail("the first press lost its answer: \(answer)") }
    _ = presence.takeOpening()
    right.holds = false
}

/// What counts as a press, and that it counts once.
@MainActor
func checkPresses() {
    func expect(_ holds: Bool, _ what: String) { if !holds { fail(what) } }
    var once = OneTime(seconds: 2)
    expect(!once.take(100), "nothing counts as a press")
    once.begin(100)
    expect(once.take(102) && !once.take(102), "a press does not count exactly once")
    once.begin(100)
    expect(!once.take(102.1) && !once.take(101), "an old press counts, or is kept")
    once.begin(100)
    expect(!once.take(99), "a press of the future counts")

    let page = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
    func mouse(_ type: NSEvent.EventType, y: CGFloat = 50) -> Bool {
        NSEvent.mouseEvent(with: type, location: NSPoint(x: 50, y: y), modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 0).map { PersonAtWindow.isPress($0, in: page) } ?? false
    }
    func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = [], isRepeat: Bool = false) -> Bool {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                         characters: " ", charactersIgnoringModifiers: " ", isARepeat: isRepeat, keyCode: code)
            .map { PersonAtWindow.isPress($0, in: page) } ?? false
    }
    expect(mouse(.leftMouseUp) && key(36) && key(49) && key(76), "a click, Return, Space or Enter is no press")
    expect(!mouse(.leftMouseUp, y: 120), "a click on the title bar is a press")
    expect(!mouse(.leftMouseDown) && !mouse(.leftMouseDragged) && !mouse(.rightMouseDown), "another mouse act is a press")
    expect(!key(0) && !key(36, isRepeat: true) && !key(49, .command) && !key(36, .control), "another key is a press")
}
