import AppKit
import WebKit

// Runs the app's own window, channel and server far outside every screen, with no Dock icon
// and never active, so nobody sees it.
//   map-check <resources> <frames.js> <seconds> <picture.png>
//   map-check --installed <home>    no window: start the server Wolfmux installed under a throwaway
//                                   home, ask it for the page, and print what the app would say;
//                                   it ends when standard input does
//   map-check --trial <app> <home>  the same for the server inside the trial app
//   map-check --picture <app> <home> <picture.png>
//                                   the window over the trial app's server and the data of that home
//   map-check --about <app>         print what the About window calls this build
//   map-check --needs <home> <homebrew> <folder>
//                                   the alert and the window text that name the command to get Wolfmux,
//                                   for that home and that made-up Homebrew folder, with a picture of each
//   map-check --given-up            count the descriptors left by requests the page gave up early
//   map-check --theme               the theme choice and theme files, with made-up file panels
//   map-check --rules               who counts as the person at the window
//   map-check --titlebar <folder>   pictures of the title bar sign
//   map-check --settings <settings.json> <folder> <resources> [logic|pictures|page]
//                                   the settings window against made-up rows, with pictures of its states
//   map-check --links <resources>   which links leave the map: real clicks and scripts, no browser opened
//   map-check --switch <home> <step>...
//                                   as the main program of a signed copy of the app: the switch, step by step
//   map-check --touch <home> <key.pem> <picture.png>    one list through the sheet, with a software key
//   map-check --settings-touch <home> <key.pem> <project> <team> <name> <value>    one change of a setting, with a software key
//   map-check --terminal-touch <folder>    the sheet for one agent's terminal, with a software key
//   map-check --act <home> <key.pem> <picture.png> <request> <step>...    one act through its sheet, with a software key
//   map-check --touch-setup <home> <key.pem> <place> <step>    store or remove a key with a fake administrator window
//   map-check --touch-key <home>    a real key in a throwaway home; it may never raise a prompt
//   map-check --command [<app>]     start nothing: print the command for this account's real data
//
// WebKit stops drawing in a window nobody can see. This program, and only this program, turns
// that off through a private WebKit switch. The app itself does not contain it.

let arguments = CommandLine.arguments
if arguments.count >= 2, arguments[1] == "--command" {
    let command = arguments.count == 3 ? ServerCommand.trial(app: URL(fileURLWithPath: arguments[2])) : .installed()
    print(([command.python.path] + command.arguments).joined(separator: "\n"))
    print("HOME=\(command.environment["HOME"] ?? "")")
    exit(0)
}
if arguments.count == 3, arguments[1] == "--about" {
    guard let bundle = Bundle(path: arguments[2]) else { fail("no app there") }
    print(About(bundle: bundle).title)
    exit(0)
}
if arguments.count == 5, arguments[1] == "--touch" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    checkTouch(home: arguments[2], keyFile: arguments[3], picture: arguments[4])
}
if arguments.count == 3, arguments[1] == "--terminal-touch" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    checkTerminalTouch(folder: arguments[2])
}
if arguments.count >= 6, arguments[1] == "--act" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    checkAct(home: arguments[2], keyFile: arguments[3], picture: arguments[4], request: arguments[5], steps: Array(arguments[6...]))
}
if arguments.count == 6, arguments[1] == "--touch-setup" {
    checkTouchSetup(home: arguments[2], keyFile: arguments[3], place: arguments[4], step: arguments[5])
}
if arguments.count == 2, arguments[1] == "--theme" {
    Task { @MainActor in
        let failed = await checkTheme()
        print(failed.isEmpty ? "theme checks: ok" : "FAIL: " + failed.joined(separator: "; "))
        exit(failed.isEmpty ? 0 : 1)
    }
    RunLoop.main.run()
}
if arguments.count == 3, arguments[1] == "--touch-key" { checkTouchKey(home: arguments[2]) }
if arguments.count == 8, arguments[1] == "--settings-touch" { checkSettingsTouch() }
if arguments.count == 3, arguments[1] == "--installed" { checkServer(.installed(home: arguments[2]), home: arguments[2]) }
if arguments.count == 4, arguments[1] == "--trial" {
    checkServer(.trial(app: URL(fileURLWithPath: arguments[2]), home: arguments[3]), home: arguments[3])
}
if arguments.count == 5, arguments[1] == "--needs" {
    NSApplication.shared.setActivationPolicy(.prohibited)
    MainActor.assumeIsolated { checkNeeds(home: arguments[2], homebrew: arguments[3], pictures: arguments[4]) }
}
if arguments.count == 2, arguments[1] == "--given-up" { checkGivenUpRequests() }
if arguments.count == 2, arguments[1] == "--rules" { MainActor.assumeIsolated { checkRules() } }
if arguments.count >= 4, arguments[1] == "--switch" {
    MainActor.assumeIsolated { checkSwitch(home: arguments[2], steps: Array(arguments[3...])) }
}
let onlyTitleBar = arguments.count == 3 && arguments[1] == "--titlebar"
let onlySettings = (5...6).contains(arguments.count) && arguments[1] == "--settings"
let onlyLinks = arguments.count == 3 && arguments[1] == "--links"
let onlyPicture = arguments.count == 5 && arguments[1] == "--picture"
let seconds = arguments.count == 5 ? Double(arguments[3]) ?? 0 : 0
guard onlyTitleBar || onlySettings || onlyLinks || arguments.count == 5, onlyTitleBar || onlySettings || onlyLinks || onlyPicture || Double(arguments[3]) != nil else {
    FileHandle.standardError.write(Data("usage: map-check <resources> <frames.js> <seconds> <picture.png>\n".utf8))
    exit(64)
}

func fail(_ what: String) -> Never {
    FileHandle.standardError.write(Data("map-check: \(what)\n".utf8))
    exit(1)
}

func openDescriptors() -> Int {
    (0..<getdtablesize()).filter { fcntl($0, F_GETFD) != -1 }.count
}

/// A page can give up a request before it starts. Then nothing of it may stay open.
func checkGivenUpRequests() -> Never {
    guard let line = try? Channel.open() else { fail("no channel") }
    let before = openDescriptors()
    for _ in 0..<50 {
        let exchange = Exchange()
        exchange.cancel()
        let reply = try? line.channel.send(method: "GET", target: "/", headers: [], body: Data(), exchange: exchange)
        guard reply == nil else { fail("a request that was given up got a reply") }
    }
    print("left open \(openDescriptors() - before)")
    exit(0)
}

func checkServer(_ command: ServerCommand, home: String) -> Never {
    guard home != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
    do {
        let server = try MapServerProcess(command: command) { end in
            print("says \(end.whole)\(end.takeOver.map { " | \($0)" } ?? "")")
            exit(0)
        }
        DispatchQueue.global().async {
            let headers = [("Sec-Fetch-Site", "same-origin")]
            for target in ["/", "/api/snapshot"] {
                guard let reply = try? server.channel.send(method: "GET", target: target, headers: headers, body: Data())
                else { return }  // The server has gone; its exit says why.
                print("reply \(target) \(reply.status) \(String(decoding: reply.body, as: UTF8.self).prefix(200))")
            }
            if command.signedApp != nil {
                let own = [("Origin", "http://\(Channel.host)"), ("Content-Type", "application/json"), ("Content-Length", "2")]
                guard let reply = try? server.channel.send(
                    method: "POST", target: "/api/term/ask", headers: headers + own, body: Data("{}".utf8)) else { return }
                print("reply ask \(reply.status) \(String(decoding: reply.body, as: UTF8.self))")
            }
            _ = FileHandle.standardInput.readDataToEndOfFile()  // Serve until the caller has seen enough.
            DispatchQueue.main.async {
                server.endAndWait()  // As the app does when it quits.
                usleep(300_000)  // Time for what must not happen: a text or an error file about that end.
                exit(0)
            }
        }
        dispatchMain()
    } catch {
        print("says \((error as? ServerCommand.Refusal)?.text ?? "\(error)")")
        exit(0)
    }
}

func drawWithoutScreen(_ view: WKWebView) {
    let selector = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
    guard view.responds(to: selector) else { fail("this WebKit cannot draw off screen") }
    typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
    unsafeBitCast(view.method(for: selector), to: Setter.self)(view, selector, false)
}

/// Every claim about the page and the channel that can be checked from inside the page.
let pageChecks = """
const out = {};
const status = async (path, options) => {
  try { return (await fetch(path, options)).status; } catch { return 'blocked'; }
};
out.address = location.href;
out.agentsShown = (await (await fetch('/api/snapshot')).json())
  .projects.flatMap((p) => p.teams).flatMap((t) => t.agents).length;
out.warning = document.querySelector('.wm-map-auth-error')?.textContent ?? null;
out.rules = await status('/api/rules');
out.missing = await status('/assets/none.js');
out.otherSite = await status('http://127.0.0.1:9/');
const { token } = await (await fetch('/api/session')).json();
const send = (body) => fetch('/api/send', { method: 'POST', body,
  headers: { 'Content-Type': 'application/json', 'X-Wolfmux-Map-Token': token } });
const answer = await send(JSON.stringify({ agent: 'made/up/nobody', text: 'x', id: crypto.randomUUID() }));
out.sendToNobody = [answer.status, await answer.json()];
out.manyAtOnce = (await Promise.all(Array.from({ length: 40 }, () => status('/api/events'))))
  .every((code) => code === 200);
// The panel of one agent, opened as a person would.
const until = async (find) => {
  for (let turn = 0; turn < 50; turn += 1) {
    const found = find();
    if (found) return found;
    await new Promise((done) => setTimeout(done, 100));
  }
  return null;
};
const named = (kind, start) => [...document.querySelectorAll(kind)]
  .find((one) => (one.getAttribute('aria-label') || one.textContent).trim().startsWith(start));
(await until(() => named('button', 'Find teams and agents')))?.click();
const search = await until(() => document.querySelector('input[type=search]'));
if (search) { search.value = 'reader'; search.dispatchEvent(new Event('input', { bubbles: true })); }
(await until(() => named('button', 'reader')))?.click();
const tab = await until(() => named('[role=tab]', 'Terminal'));
out.terminalTab = tab && [tab.textContent, tab.disabled];
// A terminal's output: parts come one by one, through a silence, until the page ends it.
const term = (path, headers, more) => fetch('/api/term/made-up' + path, { headers, ...more });
out.termWithoutRight = (await term('/out', {})).status;
const ending = new AbortController();
const begun = performance.now();
const reader = (await term('/out', { 'X-Map-Term': 'made-up-right' }, { signal: ending.signal })).body.getReader();
const part = async () => [new TextDecoder().decode((await reader.read()).value), Math.round((performance.now() - begun) / 1000)];
out.termParts = [await part(), await part()];
ending.abort();
await new Promise((done) => setTimeout(done, 7000));
out.termAfter = await (await term('/state', { 'X-Map-Ticket': 'made-up-ticket' })).json();
return JSON.stringify(out);
"""

@MainActor
func savePicture(of map: MapWindow) async throws {
    let picture = try await map.webView.takeSnapshot(configuration: nil)
    guard let tiff = picture.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { fail("no picture") }
    try png.write(to: URL(fileURLWithPath: arguments[4]))
}

@MainActor
func run() async throws {
    if onlyTitleBar { try await savePictures(to: arguments[2]) }
    if onlyLinks { try await checkLinks(resources: arguments[2]) }
    if onlySettings { try await SettingsWindowChecks.run() }
    let command = onlyPicture
        ? ServerCommand.trial(app: URL(fileURLWithPath: arguments[2]), home: arguments[3])
        : .madeUp(resources: URL(fileURLWithPath: arguments[1]))
    let server = try MapServerProcess(command: command) { end in
        fail("the server ended: \(end.text)")
    }
    let presence = MadeUpPresence()  // A locked Mac must not fail the checks.
    let map = MapWindow(channel: server.channel, presence: presence, style: [.borderless])
    drawWithoutScreen(map.webView)
    let away = NSPoint(x: -20000, y: -20000)
    map.window.setFrameOrigin(away)
    map.window.orderBack(nil)
    map.window.setFrameOrigin(away)
    guard map.window.screen == nil else { fail("the window is on a screen") }
    map.load()

    let deadline = Date().addingTimeInterval(20)
    while true {
        try await Task.sleep(for: .milliseconds(250))
        let ready = try? await map.webView.evaluateJavaScript(
            "Boolean(document.querySelector('canvas')) && document.readyState === 'complete'") as? Bool
        if ready == true { break }
        if Date() > deadline { fail("the map did not appear") }
    }
    try await Task.sleep(for: .seconds(4))  // The first flight of the camera and the first poll.

    if onlyPicture {
        // Counts only: with real data no name goes to the terminal, and nothing is sent.
        try await Task.sleep(for: .seconds(8))
        let counts = try await map.webView.callAsyncJavaScript("""
            const teams = (await (await fetch('/api/snapshot')).json()).projects.flatMap((p) => p.teams);
            return JSON.stringify({ teams: teams.length, agents: teams.flatMap((t) => t.agents).length,
              rules: (await fetch('/api/rules')).status });
            """, contentWorld: .page)
        print("counts \(counts as? String ?? "none")")
        try await savePicture(of: map)
        exit(0)
    }
    let checks = try await map.webView.callAsyncJavaScript(pageChecks, contentWorld: .page)
    print("checks \(checks as? String ?? "none")")
    try await checkPerson(on: map, presence, server.channel)
    try await checkAsk(on: map, presence)
    try await checkAnswerAsk(on: map, presence)
    try await checkTerminalAsk(on: map, presence)
    try await checkActAsk(on: map)
    if seconds > 0 {
        let source = try String(contentsOfFile: arguments[2], encoding: .utf8)
        let frames = try await map.webView.callAsyncJavaScript(source, arguments: ["seconds": seconds], contentWorld: .page)
        print("frames \(frames as? String ?? "none")")
    }
    try await savePicture(of: map)
    print("active \(NSApp.isActive)")

    // A page that keeps crashing: three new tries, then the text and no more loading.
    for crash in 1...4 {
        map.webViewWebContentProcessDidTerminate(map.webView)
        guard (map.notice == nil) == (crash < 4) else { fail("crash \(crash): \(map.notice ?? "still loading")") }
    }
    guard map.notice == MapServerProcess.stopped, map.window.contentView !== map.webView else { fail("no stopped text") }
    print("crashes stopped after 3 tries")
    map.reload()
    guard map.notice == nil, map.window.contentView === map.webView else { fail("Reload did not bring the page back") }
    map.serverStopped(ServerEnd(text: "gone"))
    map.reload()
    guard map.notice == "gone" else { fail("Reload hid that the server is gone") }
    print("reload brings a crashed page back, and not a stopped server")
    exit(0)
}

NSApplication.shared.setActivationPolicy(.prohibited)
Task { @MainActor in
    do { try await run() } catch { fail("\(error)") }
}
NSApplication.shared.run()
