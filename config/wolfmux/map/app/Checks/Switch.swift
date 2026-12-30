import AppKit
import LocalAuthentication
import SwiftUI
import WebKit

// The checks of "Let me type into agents". The person's proof is made up in every one of them:
// nothing here asks for Touch ID or a password.

@MainActor
final class MadeUpPresence: Presence {
    var isActing = true
    var isScreenOpen = true
    var isPressed = false
    private var mayOpen = false

    func takePress() -> Bool {
        defer { isPressed = false }
        return isPressed
    }

    func allowOneOpening() { mayOpen = true }

    func takeOpening() -> Bool {
        defer { mayOpen = false }
        return mayOpen
    }
}

private struct MadeUpProof: PersonProof {
    let refusal: LAError.Code?

    func ask() async throws {
        if let refusal { throw SystemProof.problem(for: LAError(refusal)) }
    }
}

private func expect(_ holds: Bool, _ what: String) {
    if !holds { fail(what) }
}

/// Runs as the main program of a signed app: the app's own server, channel and switch, one step after the other.
@MainActor
func checkSwitch(home: String, steps: [String]) -> Never {
    guard home != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
    Task { @MainActor in
        do {
            let server = try MapServerProcess(command: .trial(app: Bundle.main.bundleURL, home: home)) { fail("the server ended: \($0)") }
            for step in steps { try await take(step, server.channel) }
            exit(0)
        } catch { fail("\(error)") }
    }
    while true { RunLoop.main.run() }
}

@MainActor
private func take(_ step: String, _ channel: Channel) async throws {
    let refusal: LAError.Code? = ["cancel": .userCancel, "wrong": .authenticationFailed][step]
    let typing = TypingSwitch(right: ServerTyping(
        channel: channel, proof: MadeUpProof(refusal: refusal), isScreenOpen: { step != "locked" }))
    await typing.refresh()
    switch step {
    case "state": break
    case "press":  // The map's own way.
        let presence = MadeUpPresence()
        presence.isPressed = true
        let answer = await TypingAsk(typing: typing, presence: presence).answer()
        print("press \(answer.rawValue) \(typing.isOn ? "on" : "off")")
        return
    case "on", "cancel", "wrong", "locked": await typing.set(true)
    case "off": await typing.set(false)
    default:  // A path that the page asks for.
        let headers = [("Sec-Fetch-Site", "same-origin"), ("Origin", "http://\(Channel.host)"),
                       ("Content-Type", "application/json"), ("Content-Length", "2")]
        let reply = try await Task.detached {
            try channel.send(method: "POST", target: step, headers: headers, body: Data("{}".utf8))
        }.value
        print("\(step) \(reply.status) \(String(decoding: reply.body, as: UTF8.self))")
        return
    }
    print("\(step) \(typing.isOn ? "on" : "off") \(typing.problem ?? "-")")
}

/// What decides whether a key may go on, without a window.
@MainActor
func checkRules() -> Never {
    let limit = PersonAtWindow.actSeconds
    expect(!PersonAtWindow.isRecent(nil, now: 100), "no act counts as recent")
    expect(PersonAtWindow.isRecent(100, now: 100 + limit), "an act does not last its time")
    expect(!PersonAtWindow.isRecent(100, now: 100.1 + limit), "an old act counts")
    expect(!PersonAtWindow.isRecent(100, now: 99), "an act of the future counts")

    let console = kCGSessionOnConsoleKey as String
    expect(PersonAtWindow.isOpen([console: true]), "an open screen counts as locked")
    expect(!PersonAtWindow.isOpen([console: true, "CGSSessionScreenIsLocked": true]), "a locked screen counts as open")
    expect(!PersonAtWindow.isOpen([console: false]), "another user's screen counts as open")
    expect(!PersonAtWindow.isOpen([:]) && !PersonAtWindow.isOpen(nil), "an unclear screen counts as open")

    var request = URLRequest(url: PageLoader.home)
    request.setValue("1", forHTTPHeaderField: "X-Map-Person")
    request.setValue("right", forHTTPHeaderField: "X-Map-Term")
    let names = PageLoader.headers(for: request, method: "POST").map { $0.0.lowercased() }
    expect(names.contains("x-map-term") && !names.contains("x-map-person"), "the page's own word about the person goes on")

    let number = "0123456789abcdef"
    for target in ["/api/term/open", "/api/term/\(number)/in"] { expect(PageLoader.isTyping(target), target) }
    for target in ["/api/term/\(number)/resize", "/api/term/\(number)/in?", "/api/term/session", "/typing"] {
        expect(!PageLoader.isTyping(target), target)
    }

    for code in [LAError.Code.userCancel, .appCancel, .systemCancel] {
        expect(SystemProof.problem(for: LAError(code)).text == "It stays off: you cancelled.", "\(code)")
    }
    for error in [LAError(.authenticationFailed), LAError(.biometryLockout), CocoaError(.featureUnsupported)] as [Error] {
        expect(SystemProof.problem(for: error).text == "It stays off: Touch ID or the password was not accepted.", "\(error)")
    }
    checkPresses()
    print("rules hold")
    exit(0)
}

private let typeFromPage = """
const send = async (path) => {
  const reply = await fetch(path, { method: 'POST', body: '{}', headers: {
    'Content-Type': 'application/json', 'X-Map-Term': 'made-up-right', 'X-Map-Person': '1' } });
  const answer = await reply.json();
  return [reply.status, answer.error ?? answer.person].join(' ');
};
return [await send('/api/term/open'), await send('/api/term/0123456789abcdef/in')].join(', ');
"""

private let turnOnFromPage = """
const paths = ['/typing', '/typing?', '//typing', '/api/typing', '/api/term/on', '/api/term/typing', '/%74yping', '/api/../typing'];
const found = [];
for (const path of paths) for (const method of ['GET', 'POST', 'PUT', 'n']) {
  if (method === 'GET' && path.startsWith('/api/term/')) continue;  // The made-up terminals answer any.
  try {
    const reply = await fetch(path, { method, body: method === 'GET' ? undefined : '{"on": true}',
      headers: { 'Content-Type': 'application/json', 'X-Map-Person': '1', 'X-Asker': 'n' } });
    if (reply.ok) found.push(method + ' ' + path);
  } catch {}
}
return found.join(', ');
"""

private let readUntilTheEnd = """
const reader = (await fetch('/api/term/made-up/out', { headers: { 'X-Map-Term': 'made-up-right' } })).body.getReader();
window.streamEnd = (async () => { try { while (!(await reader.read()).done); return 'ended'; } catch { return 'ended'; } })();
"""

/// The page of the hidden window, with a person who is there, who is not, and behind a locked screen.
@MainActor
func checkPerson(on map: MapWindow, _ presence: MadeUpPresence, _ channel: Channel) async throws {
    func ask(_ script: String) async throws -> String? {
        try await map.webView.callAsyncJavaScript(script, contentWorld: .page) as? String
    }
    let typing = ServerTyping(channel: channel, proof: MadeUpProof(refusal: nil))
    let found = try await ask(turnOnFromPage)
    expect(found == "", "the page got an answer from \(found ?? "nothing")")
    let before = try await typing.state()
    expect(before.since == nil, "the page turned the switch on")

    let there = try await ask(typeFromPage)
    expect(there == "200 true, 200 true", "with the person: \(there ?? "nothing")")
    presence.isActing = false
    let gone = try await ask(typeFromPage)
    expect(gone == "200 false, 200 false", "without the person: \(gone ?? "nothing")")
    presence.isActing = true

    _ = try await map.webView.callAsyncJavaScript(readUntilTheEnd, contentWorld: .page)
    presence.isScreenOpen = false
    let end = try await ask("return await Promise.race([window.streamEnd, new Promise((done) => setTimeout(done, 6000, 'open'))])")
    expect(end == "ended", "the output goes on behind a locked screen")
    let locked = try await ask(typeFromPage)
    expect(locked == "403 person, 403 person", "behind a locked screen: \(locked ?? "nothing")")
    presence.isScreenOpen = true
    let back = try await ask(typeFromPage)
    expect(back == "200 true, 200 true", "after the lock: \(back ?? "nothing")")

    // The real one, in a program that is never active.
    let real = PersonAtWindow(window: map.window)
    if let key = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: map.window.windowNumber,
                                  context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0) {
        real.saw(key)
    }
    expect(!real.isActing, "a window behind others counts as typed into")
    if let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: map.window.windowNumber,
                                    context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36) {
        real.saw(press)
    }
    expect(!real.takePress(), "a press in a window behind others may ask for a proof")
    print("person decides about keys")
}

private struct FixedRight: TypingRight {
    let now: TypingState
    func state() async throws -> TypingState { now }
    func turnOn() async throws -> TypingState { now }
    func turnOff() async throws -> TypingState { now }
}

/// The settings window and the title bar, light and dark, drawn without ever showing them.
@MainActor
func savePictures(to folder: String) async throws {
    let states = ["off": TypingState(), "on": TypingState(since: Date()),
                  "cancelled": TypingState(problem: SystemProof.problem(for: LAError(.userCancel)).text)]
    let bars: [(String, NSAppearance.Name)] = [("light", .aqua), ("dark", .darkAqua)]
    for (look, name) in bars {
        for (label, state) in states {
            let typing = TypingSwitch(right: FixedRight(now: state))
            await typing.refresh()
            let map = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 120),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            map.title = "Wolfmux Map"
            let sign = TypingSign(typing: typing) {}
            map.addTitlebarAccessoryViewController(sign.accessory)
            for (window, kind) in [(SettingsWindow(typing: typing).window, "settings"), (map, "titlebar")] {
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: name)
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(200))
                expect(!window.isVisible, "a window is on a screen")
                try save(window, to: "\(folder)/\(kind)-\(label)-\(look).png")
                window.close()
            }
        }
    }
    print("pictures saved")
    exit(0)
}

@MainActor
private func save(_ window: NSWindow, to path: String) throws {
    guard let frame = window.contentView?.superview, let image = frame.bitmapImageRepForCachingDisplay(in: frame.bounds)
    else { fail("no picture") }
    frame.cacheDisplay(in: frame.bounds, to: image)
    guard let png = image.representation(using: .png, properties: [:]) else { fail("no picture") }
    try png.write(to: URL(fileURLWithPath: path))
}
