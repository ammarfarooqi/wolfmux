import AppKit
import WebKit

// Which links leave the map, with real mouse events on a page nobody sees. The browser is made up.

let allowedLinks = [
    "https://github.com/example-org/shop/pull/101",
    "https://github.com/Example_1/shop.js/pull/1",
    "https://github.com/a/.github/pull/9999999999",
]

let refusedLinks = [
    "http://github.com/o/n/pull/1", "ftp://github.com/o/n/pull/1", "file:///o/n/pull/1", "javascript:void(0)",
    "github://github.com/o/n/pull/1", "wolfmux-map://github.com/o/n/pull/1",
    "https://www.github.com/o/n/pull/1", "https://github.com.example.org/o/n/pull/1", "https://github.com./o/n/pull/1",
    "https://gist.github.com/o/n/pull/1", "https://example.org/o/n/pull/1", "https://g\u{0456}thub.com/o/n/pull/1",
    "https://person@github.com/o/n/pull/1", "https://person:word@github.com/o/n/pull/1",
    "https://github.com@example.org/o/n/pull/1", "https://github.com:8443/o/n/pull/1",
    "https://github.com/o/n/pull/1?", "https://github.com/o/n/pull/1?x=1",
    "https://github.com/o/n/pull/1#", "https://github.com/o/n/pull/1#files",
    "https://github.com/o/n/pull/1/", "https://github.com/o/n/pull/1/files", "https://github.com//o/n/pull/1",
    "https://github.com/o/n/pull/1;x", "https://github.com/x/o/n/pull/1",
    "https://github.com/o/n/pull/", "https://github.com/o/n/pull/0", "https://github.com/o/n/pull/01",
    "https://github.com/o/n/pull/-1", "https://github.com/o/n/pull/1a", "https://github.com/o/n/pull/12345678901",
    "https://github.com/o/n/pull/\u{0661}", "https://github.com/o/n/pulls/1", "https://github.com/o/n/issues/1",
    "https://github.com/o/n/PULL/1", "https://github.com/o/n", "https://github.com/", "https://github.com",
    "https://github.com/o%2Fn/x/pull/1", "https://github.com/o/%6E/pull/1", "https://github.com/o/n/pull/%31",
    "https://github.com/o/n/pull/1%20", "https://github.com/o/n/pull/1%0A", "https://github.com/o/n%00/pull/1",
    "https://github.com/\u{00FC}/n/pull/1", "https://github.com/o/%2E%2E/pull/1", "https://github.com/-o/n/pull/1",
    "https://github.com/\(String(repeating: "o", count: 40))/n/pull/1",
    "https://github.com/o/\(String(repeating: "n", count: 101))/pull/1",
]

/// One large link over the whole page.
private let placeLink = """
document.getElementById('made-up-link')?.remove();
const link = document.createElement('a');
Object.assign(link, { id: 'made-up-link', href, target, textContent: 'link' });
link.style.cssText = 'position:fixed;inset:0;z-index:2147483647;background:#fff';
document.body.append(link);
window.madeUpClicks = 0;
link.addEventListener('click', () => { window.madeUpClicks += 1; });
await new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
"""

/// What a page can try without the person: none of it may reach the browser, even just after a press.
/// Each says with reached() that all before its last step went well.
private let scripts: [(String, String)] = [
    ("link.click()", "const a = document.createElement('a'); a.href = href; document.body.append(a); reached(); a.click()"),
    ("made-up click event", """
        const a = document.createElement('a'); a.href = href; document.body.append(a);
        reached(); a.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, view: window }))
        """),
    ("asking the app", "try { window.webkit.messageHandlers.linkPress.postMessage(href) } catch {} const a = document.createElement('a'); a.href = href; document.body.append(a); reached(); a.click()"),
    ("location", "reached(); location.href = href"),
    ("replace", "reached(); location.replace(href)"),
    ("window.open", "reached(); window.open(href)"),
    ("window.open in place", "reached(); window.open(href, '_self')"),
    ("form", "const f = document.createElement('form'); f.action = href; document.body.append(f); reached(); f.submit()"),
    ("refresh", "const m = document.createElement('meta'); m.httpEquiv = 'refresh'; m.content = '0;url=' + href; reached(); document.head.append(m)"),
    ("frame", "const f = document.createElement('iframe'); f.src = href; reached(); document.body.append(f)"),
    ("link in a frame", """
        const f = document.createElement('iframe'); document.body.append(f);
        const a = f.contentDocument.createElement('a'); a.href = href; f.contentDocument.body.append(a); reached(); a.click()
        """),
    ("link in a frame for the whole window", """
        const f = document.createElement('iframe'); document.body.append(f);
        const a = f.contentDocument.createElement('a'); a.href = href; a.target = '_top'; f.contentDocument.body.append(a); reached(); a.click()
        """),
    ("link for a frame", """
        const f = document.createElement('iframe'); f.name = 'inner'; document.body.append(f);
        const a = document.createElement('a'); a.href = href; a.target = 'inner'; document.body.append(a); reached(); a.click()
        """),
]

/// These click a link. With the press on that same link still unused they would open it, which is allowed
/// once: so they go for another pull request then.
private let linkClicks: Set<String> = ["link.click()", "made-up click event", "asking the app"]

@MainActor
func checkLinks(resources: String) async throws -> Never {
    let server = try MapServerProcess(command: .madeUp(resources: URL(fileURLWithPath: resources))) { fail("the server ended: \($0.text)") }
    let presence = MadeUpPresence()
    let map = MapWindow(channel: server.channel, presence: presence, style: [.borderless])
    var opened: [String] = []
    map.openInBrowser = { opened.append($0.absoluteString) }
    drawWithoutScreen(map.webView)
    map.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    map.window.orderBack(nil)
    map.window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
    guard map.window.screen == nil else { fail("the window is on a screen") }
    if map.webView.allowsLinkPreview { fail("a link can load its page in a preview") }

    func freshPage() async throws {
        // The old page stays until the new one arrives, and it is complete too.
        _ = try? await map.webView.evaluateJavaScript("window.isOldPage = true; 0")
        map.load()
        for _ in 0..<80 {
            try await Task.sleep(for: .milliseconds(100))
            let ready = try? await map.webView.evaluateJavaScript(
                "!window.isOldPage && document.readyState === 'complete' && Boolean(document.querySelector('canvas'))") as? Bool
            if ready == true { return }
        }
        fail("the map did not appear")
    }
    /// `saw` gets each event first, as the app's own watch on events does.
    func click(_ href: String, target: String = "", doing script: String = "0", saw: (NSEvent) -> Void = { _ in }) async throws {
        _ = try await map.webView.callAsyncJavaScript(placeLink, arguments: ["href": href, "target": target], contentWorld: .page)
        _ = try await map.webView.evaluateJavaScript(script)
        for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: kind, location: NSPoint(x: 400, y: 300), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: map.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) else { fail("no event") }
            saw(event)
            if kind == .leftMouseDown { map.webView.mouseDown(with: event) } else { map.webView.mouseUp(with: event) }
        }
        try await clicked(href)
    }
    func press(_ href: String) async throws {
        _ = try await map.webView.callAsyncJavaScript(placeLink, arguments: ["href": href, "target": ""], contentWorld: .page)
        _ = try await map.webView.evaluateJavaScript("document.getElementById('made-up-link').focus(); 0")
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(
                with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: map.window.windowNumber, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
                isARepeat: false, keyCode: 36) else { fail("no event") }
            if kind == .keyDown { map.webView.keyDown(with: event) } else { map.webView.keyUp(with: event) }
        }
        try await clicked(href)
    }
    func clicked(_ href: String) async throws {
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(30))
            guard try await map.webView.evaluateJavaScript("window.madeUpClicks") as? Int == 1 else { continue }
            return try await Task.sleep(for: .milliseconds(100))  // The way from the click to the decision.
        }
        fail("the click on \(href) did not reach the page")
    }
    func expect(_ wanted: [String], _ what: String) {
        if opened != wanted { fail("\(what) opened \(opened)") }
        if !PageLoader.isOwnPage(map.webView.url) { fail("\(what) moved the map window") }
        opened = []
    }

    try await freshPage()
    for link in allowedLinks {
        for target in ["", "_blank"] {
            presence.isPressed = true
            try await click(link, target: target)
            expect([link], "\(link) \(target)")
            if presence.isPressed { fail("a press opened more than one link") }
        }
    }
    print("opened \(allowedLinks.count)")

    for link in refusedLinks {
        presence.isPressed = true
        try await click(link)
        expect([], link)
        if !presence.isPressed { fail("\(link) used up the press") }
    }
    print("refused \(refusedLinks.count)")

    presence.isPressed = false
    try await click(allowedLinks[0])
    expect([], "a link without a press")
    _ = try await map.webView.evaluateJavaScript("document.getElementById('made-up-link').click(); 0")
    try await Task.sleep(for: .milliseconds(300))
    expect([], "a script that clicks a link")

    // A real click elsewhere, and what a script then makes of it.
    let other = "https://github.com/example-org/other/pull/7"
    for script in ["document.getElementById('made-up-link').onclick = (e) => { e.preventDefault(); const a = document.createElement('a'); a.href = '\(other)'; document.body.append(a); a.click(); }; 0",
                   "document.getElementById('made-up-link').onclick = (e) => { e.currentTarget.href = '\(other)'; }; 0"] {
        presence.isPressed = true
        try await click(allowedLinks[0], doing: script)
        expect([], "a click turned to another address")
    }

    // The page takes the click for itself and follows the same address by script, in the page or outside it.
    for place in ["document.body.append(a);", ""] {
        presence.isPressed = true
        try await click(allowedLinks[0], doing: """
            document.getElementById('made-up-link').onclick = (e) => {
              e.preventDefault(); const a = document.createElement('a'); a.href = '\(allowedLinks[0])'; \(place) a.click();
            }; 0
            """)
        try await Task.sleep(for: .milliseconds(300))
        expect([], "a click the page took for itself")
    }

    // One press opens once, whatever scripts add to it.
    let again = "for (const _ of [1, 2]) { const a = document.createElement('a'); a.href = '\(allowedLinks[0])'; document.body.append(a); a.click(); } 0"
    presence.isPressed = true
    try await click(allowedLinks[0])
    expect([allowedLinks[0]], "a press before two script clicks")
    presence.isPressed = true  // Only the press on the link is used up.
    _ = try await map.webView.evaluateJavaScript(again)
    try await Task.sleep(for: .milliseconds(300))
    expect([], "two script clicks after a press")

    // A press that has not opened anything yet counts for 2 seconds. The short wait shows that it is
    // the time that ends it.
    for (wait, wanted) in [(0.3, [allowedLinks[0]]), (2.3, [])] {
        presence.isPressed = true
        try await click(allowedLinks[0], doing: "document.getElementById('made-up-link').onclick = (e) => { e.currentTarget.href = '\(other)'; }; 0")
        expect([], "a press whose link changed")
        try await Task.sleep(for: .seconds(wait))
        _ = try await map.webView.evaluateJavaScript(again)
        try await Task.sleep(for: .milliseconds(300))
        expect(wanted, "a press \(wait) seconds old")
    }

    // The same for a navigation without its press: a script follows the address, and the person then
    // presses that address, but the page sends the link elsewhere.
    let noPullRequest = "https://example.org/"
    let sentElsewhere = "document.getElementById('made-up-link').onclick = (e) => { e.currentTarget.href = '\(noPullRequest)'; }; 0"
    for (wait, wanted) in [(0.3, [allowedLinks[0]]), (2.3, [])] {
        presence.isPressed = true
        _ = try await map.webView.evaluateJavaScript(again)
        try await Task.sleep(for: .seconds(wait))
        try await click(allowedLinks[0], doing: sentElsewhere)
        expect(wanted, "a navigation \(wait) seconds old")
    }
    // The old navigation is dropped, and the fresh press still counts.
    _ = try await map.webView.evaluateJavaScript(again)
    try await Task.sleep(for: .milliseconds(300))
    expect([allowedLinks[0]], "a fresh press after an old navigation")

    // The app's own presence, fed with the same events. Only "in front" is made up.
    var isInFront = true
    let person = PersonAtWindow(window: map.window, isInFront: { isInFront })
    map.loader.presence = person
    try await click(allowedLinks[0], saw: person.saw)
    expect([allowedLinks[0]], "a click the app saw")
    try await click(allowedLinks[0])
    expect([], "a click the app did not see")
    isInFront = false
    try await click(allowedLinks[0], saw: person.saw)
    expect([], "a click in a window behind others")
    map.loader.presence = presence

    // The keyboard: Return on the link that has the focus.
    presence.isPressed = true
    map.window.makeFirstResponder(map.webView)
    try await press(allowedLinks[1])
    expect([allowedLinks[1]], "Return on a link")

    func run(_ script: String, _ what: String, isHeld: Bool, to href: String, opens wanted: [String] = []) async throws {
        let run = isHeld ? "\(what), with a press unused," : what
        try await freshPage()
        presence.isPressed = true
        if isHeld {
            try await click(allowedLinks[0], doing: sentElsewhere)
            expect([], "the press before \(what)")
        }
        // An error does not matter once the last step was reached. The page stays, as expect() shows, and so does the mark.
        _ = try? await map.webView.callAsyncJavaScript(
            "const reached = () => { window.madeUpReached = true; }; \(script)", arguments: ["href": href], contentWorld: .page)
        try await Task.sleep(for: .milliseconds(400))
        expect(wanted, run)
        guard try await map.webView.evaluateJavaScript("window.madeUpReached === true") as? Bool == true else {
            fail("\(run) stopped before its last step")
        }
    }

    // The unused press in the runs below is a live one: the same script opens its address with it, once.
    try await run(scripts[0].1, scripts[0].0, isHeld: true, to: allowedLinks[0], opens: [allowedLinks[0]])

    // Each script without a press on a link, and then with a real one on the same address that is still unused.
    for isHeld in [false, true] {
        for (what, script) in scripts {
            try await run(script, what, isHeld: isHeld, to: isHeld && linkClicks.contains(what) ? other : allowedLinks[0])
        }
        try await Task.sleep(for: .seconds(2.1))  // What these left behind must not meet the next presses.
    }
    try await Task.sleep(for: .seconds(1))
    expect([], "something late")
    print("scripts \(scripts.count * 2 + 11)")
    server.endAndWait()
    exit(0)
}
