import AppKit

// The app's own code, compiled as `build.sh --release` compiles it, as the main program of a copy
// of the release app. No window on the screen, no Dock icon, never active, no network, no browser.
//   <copy> --command            the command for this account's real data; nothing is started
//   <copy> --start <home> [<seconds>]
//                               the app itself over a throwaway home, up to its window, which stays
//                               hidden: print what the page gets and what the window or the alert
//                               says; quit when standard input ends. The server has <seconds> to answer
//   <copy> --quit <home>        the same, but ask nothing and quit as soon as standard input ends
//   <copy> --press <home> <picture.png>
//                               the same as --start, but each line of standard input presses the button
//                               under the text; the picture shows the window with the last such text
//   <copy> --texts              what the exit codes of a server mean, with and without Apple's tools
//   <copy> --menu <version>     press both update items of the app's own menu, while the download
//                               page would answer with <version>, or "offline"
// tests/map-release-app.sh runs it.

setvbuf(stdout, nil, _IOLBF, 0)

func fail(_ what: String) -> Never {
    FileHandle.standardError.write(Data("release-check: \(what)\n".utf8))
    exit(1)
}

/// The answer to every request of the update check. Nothing goes out.
final class MadeUpDownloadPage: URLProtocol {
    nonisolated(unsafe) static var version = ""

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, MadeUpDownloadPage.version != "offline",
              let head = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        print("asked \(url.absoluteString)")
        client?.urlProtocol(self, didReceive: head, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(MadeUpDownloadPage.version.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension URLSessionConfiguration {
    @objc class func releaseCheckEphemeral() -> URLSessionConfiguration {
        let own = releaseCheckEphemeral()  // Exchanged: this is the real one.
        own.protocolClasses = [MadeUpDownloadPage.self]
        return own
    }
}

extension NSAlert {
    /// Instead of a window: what it would say, and a press on its first button.
    @objc func releaseCheckRunModal() -> NSApplication.ModalResponse {
        print("says \(messageText) | \(buttons.map(\.title).joined(separator: ", "))")
        DispatchQueue.main.async { exit(0) }
        return .alertFirstButtonReturn
    }
}

extension NSWorkspace {
    @objc func releaseCheckOpen(_ url: URL) -> Bool {
        print("opens \(url.absoluteString)")
        return true
    }
}

/// The choice "Allow Update Checks" stays in memory: a program cannot send its settings to another
/// home folder, and this one must leave nothing in the account's.
extension UserDefaults {
    nonisolated(unsafe) static var choices: [String: Bool] = [:]

    @objc func releaseCheckSet(_ value: Bool, forKey key: String) { UserDefaults.choices[key] = value }
    @objc func releaseCheckBool(forKey key: String) -> Bool {
        UserDefaults.choices[key] ?? releaseCheckBool(forKey: key)  // Exchanged: this is the real one.
    }
}

func exchange(_ owner: AnyClass?, _ real: Selector, _ own: Selector) {
    guard let owner, let first = class_getInstanceMethod(owner, real), let second = class_getInstanceMethod(owner, own)
    else { fail("cannot catch \(real)") }
    method_exchangeImplementations(first, second)
}

@MainActor
func pressMenu(version: String) {
    MadeUpDownloadPage.version = version
    exchange(object_getClass(URLSessionConfiguration.self), NSSelectorFromString("ephemeralSessionConfiguration"),
             #selector(URLSessionConfiguration.releaseCheckEphemeral))
    exchange(NSAlert.self, #selector(NSAlert.runModal), #selector(NSAlert.releaseCheckRunModal))
    exchange(NSWorkspace.self, NSSelectorFromString("openURL:"), #selector(NSWorkspace.releaseCheckOpen(_:)))
    exchange(UserDefaults.self, NSSelectorFromString("setBool:forKey:"), #selector(UserDefaults.releaseCheckSet(_:forKey:)))
    exchange(UserDefaults.self, NSSelectorFromString("boolForKey:"), #selector(UserDefaults.releaseCheckBool(forKey:)))

    NSApplication.shared.setActivationPolicy(.prohibited)
    let bar = AppDelegate(command: .realData(home: "/nonexistent")).makeMenu()
    guard let menu = bar.items.first?.submenu,
          let check = menu.items.firstIndex(where: { $0.title == "Check for Updates…" }),
          let allow = menu.items.firstIndex(where: { $0.title == "Allow Update Checks" }) else { fail("no update items") }
    func show(_ when: String) {
        menu.update()  // As when it opens: asks the target what may be pressed.
        print("\(when): check \(menu.items[check].isEnabled), allowed \(menu.items[allow].state == .on)")
    }
    show("first")
    menu.performActionForItem(at: allow)
    show("after a press")
    menu.performActionForItem(at: check)  // Greyed out: must do nothing.
    menu.performActionForItem(at: allow)
    show("after another")
    menu.performActionForItem(at: check)
    show("while asking")
    DispatchQueue.main.asyncAfter(deadline: .now() + 15) { fail("the update check said nothing") }
    NSApplication.shared.run()
}

nonisolated(unsafe) var picture: String?  // With --press.

func quitWhenInputEnds() {
    guard picture == nil else { return }  // pressButtons() reads the input.
    DispatchQueue.global().async {
        _ = FileHandle.standardInput.readDataToEndOfFile()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}

func pressButtons(of delegate: AppDelegate) {
    DispatchQueue.global().async {
        while readLine() != nil {
            DispatchQueue.main.async { delegate.map?.button?.performClick(nil) }
        }
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}

@MainActor
func savePicture(of window: NSWindow, to path: String) {
    guard let view = window.contentView?.superview else { fail("no window") }
    view.layoutSubtreeIfNeeded()
    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail("no picture") }
    view.cacheDisplay(in: view.bounds, to: image)
    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}

/// The app's own delegate, from its launch to its quit. Only what puts something on the screen is replaced.
@MainActor
func start(_ command: ServerCommand, asks: Bool) {
    let delegate = AppDelegate(command: command, show: { map in
        guard asks else { return quitWhenInputEnds() }
        let channel = map.loader.channel
        DispatchQueue.global().async {
            for target in ["/", "/api/snapshot"] {
                guard let reply = try? channel.send(
                    method: "GET", target: target, headers: [("Sec-Fetch-Site", "same-origin")], body: Data()) else { return }
                print("reply \(target) \(reply.status) \(String(decoding: reply.body, as: UTF8.self).prefix(60))")
            }
            print("ready")
            quitWhenInputEnds()
        }
    }, refuse: { end in
        print("says \(end.whole)")
        exit(0)
    })
    if picture != nil { pressButtons(of: delegate) }
    var told: MapWindow?
    let looking = Timer(timeInterval: 0.05, repeats: true) { timer in
        MainActor.assumeIsolated {
            guard let map = delegate.map, map !== told, let notice = map.notice else { return }
            told = map
            if let picture { savePicture(of: map.window, to: picture) } else { timer.invalidate() }
            print("says \(notice)\(map.button.map { " | \($0.title)" } ?? "")")
            quitWhenInputEnds()
        }
    }
    RunLoop.main.add(looking, forMode: .common)
    NSApplication.shared.setActivationPolicy(.prohibited)
    NSApplication.shared.delegate = delegate
    withExtendedLifetime(delegate) { NSApplication.shared.run() }
}

let arguments = CommandLine.arguments
switch (arguments.dropFirst().first, arguments.count) {
case ("--command", 2):
    let command = ServerCommand.realData()
    print(([command.python.path] + command.arguments).joined(separator: "\n"))
    print("\(About(bundle: .main).title)\n\(About.note)")
case ("--start", 3), ("--start", 4), ("--quit", 3):
    guard arguments[2] != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
    var command = ServerCommand.realData(home: arguments[2])
    if arguments.count == 4 {
        guard let seconds = Double(arguments[3]) else { fail("not a number of seconds: \(arguments[3])") }
        command.answerWithin = seconds
    }
    MainActor.assumeIsolated { start(command, asks: arguments[1] == "--start") }
case ("--press", 4):
    guard arguments[2] != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
    picture = arguments[3]
    MainActor.assumeIsolated { start(.realData(home: arguments[2]), asks: true) }
case ("--texts", 2):
    let setup = WolfmuxSetup.find(home: "/made-up", homebrew: [])
    for status in Int32(0)...5 {
        for hasTools in [true, false] {
            print("\(status) \(hasTools) \(MapServerProcess.end(status: status, crashed: false, isInstalled: true, hasTools: hasTools, setup: setup).text)")
        }
    }
    print("signal \(MapServerProcess.end(status: 1, crashed: true, isInstalled: true, hasTools: true, setup: setup).text)")
case ("--menu", 3):
    MainActor.assumeIsolated { pressMenu(version: arguments[2]) }
default:
    fail("usage: --command | --start <home> [<seconds>] | --quit <home> | --press <home> <picture.png> | --texts | --menu <version>")
}
