import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let windowName = "Map"
    private let command: ServerCommand
    private let show: (MapWindow) -> Void
    private let refuse: (ServerEnd) -> Void
    private var server: MapServerProcess?
    private(set) var map: MapWindow?
    private var typing: TypingSwitch?
    private(set) var settings: SettingsWindow?
    private var touch: TouchSheet?
    private var touchSetup: TouchSetup?

    /// `show` and `refuse` are made up in the checks only, which put nothing on the screen.
    init(command: ServerCommand, show: ((MapWindow) -> Void)? = nil, refuse: ((ServerEnd) -> Void)? = nil) {
        self.command = command
        self.show = show ?? AppDelegate.showOnScreen
        self.refuse = refuse ?? AppDelegate.refuseOnScreen
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        open(command)
    }

    private func open(_ command: ServerCommand) {
        do {
            let server = try MapServerProcess(command: command) { [weak self] end in
                self?.map?.serverStopped(end) { self?.takeOver() }
            }
            let map = MapWindow(channel: server.channel)
            if command.takesOver { map.showStopping() }
            self.server = server
            self.map = map
            showTyping(of: server.channel, on: map)
            showTouch(on: map)
            map.load()
            show(map)
        } catch {
            refuse((error as? ServerCommand.Refusal)?.end ?? ServerEnd(text: ServerCommand.needsTools))
        }
    }

    /// A new window over a new server, in the place of the one that says why there is no map.
    private func takeOver() {
        let old = map?.window
        old?.setFrameAutosaveName("")  // The name goes to the new window, with its size and place.
        settings?.window.close()
        settings = nil  // It asks the server that has ended.
        open(command.takingOver())
        old?.close()
    }

    /// A change that is on its way comes to its end first. A question that still waits is taken back.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store = settings?.store, store.working != nil else { return .terminateNow }
        store.close()
        Task {
            await store.settled()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        server?.endAndWait()
    }

    private static func showOnScreen(_ map: MapWindow) {
        // The size and place of last time, or the middle of the screen the first time.
        if !map.window.setFrameUsingName(windowName) { map.window.center() }
        map.window.setFrameAutosaveName(windowName)
        map.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private static func refuseOnScreen(_ end: ServerEnd) {
        refusal(end).runModal()
        NSApp.terminate(nil)
    }

    static func refusal(_ end: ServerEnd, pasteboard: NSPasteboard = .general) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = "Wolfmux Map could not start"
        alert.informativeText = end.text
        guard let command = end.command else { return alert }
        let field = CommandField.of(command, pasteboard: pasteboard)
        alert.accessoryView = field
        field.connect(alert.addButton(withTitle: CommandField.copyTitle))  // The alert stays open: there may be more to read.
        alert.addButton(withTitle: "Quit").keyEquivalent = "\u{1b}"
        return alert
    }

    /// The settings alone do not keep the app open, and closing them does not end a minimized map.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        map.map { !$0.window.isVisible && !$0.window.isMiniaturized } ?? true
    }

    private func showTyping(of channel: Channel, on map: MapWindow) {
        let typing = TypingSwitch(right: ServerTyping(channel: channel))
        self.typing = typing
        let sign = TypingSign(typing: typing) { [weak self] in self?.openSettings(at: .safety) }
        map.window.addTitlebarAccessoryViewController(sign.accessory)
        TypingAsk.listen(on: map, typing: typing)
        map.loader.onTypingChange = { Task { await typing.refresh() } }
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: map.window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.settings?.window.close() } }
        Task { await typing.refresh() }
    }

    private func showTouch(on map: MapWindow) {
        guard let commands = TouchCommands(server: command) else { return }
        touch = TouchSheet(commands: commands)
        touchSetup = TouchSetup(commands: commands)
        map.loader.onPrepared = { [weak self] in self?.touch?.open(over: self?.map?.window, quietly: true) }
        AnswerAsk.listen(on: map, isEnrolled: { commands.isEnrolled }, open: { [weak self] isPressed in
            self?.touch?.openFromPage(over: self?.map?.window, isPressed: isPressed)
        })
    }

    @objc private func openAnswers(_ sender: Any?) {
        touch?.open(over: map?.window, quietly: false)
    }

    @objc private func setUpTouch(_ sender: Any?) {
        touchSetup?.run()
    }

    @objc private func showSettings(_ sender: Any?) { openSettings() }

    private func openSettings(at section: SettingsSection? = nil) {
        guard let typing else { return }
        let settings = self.settings ?? makeSettings(typing)
        self.settings = settings
        settings.show(section)
    }

    private func makeSettings(_ typing: TypingSwitch) -> SettingsWindow {
        guard let teamctl = SettingsTeamctl(command: command) else {
            return SettingsWindow(typing: typing, source: NoSettings(), writer: LockedSettings())
        }
        let source = TeamctlSettings(teamctl: teamctl)
        return SettingsWindow(typing: typing, source: source, writer: TouchSettings(teamctl: teamctl, source: source),
                              github: server.map { MapRepositories(channel: $0.channel) } ?? NoRepositories())
    }

    @objc private func showAbout(_ sender: Any?) {
        NSApp.orderFrontStandardAboutPanel(options: About(bundle: .main).panel)
        NSApp.activate()
    }

    @objc private func reloadMap(_ sender: Any?) {
        map?.reload()
    }

    func makeMenu() -> NSMenu {
        let bar = NSMenu()
        bar.identifier = NSUserInterfaceItemIdentifier(BuildMode.marker)
        let app = NSMenu()
        app.addItem(withTitle: "About Wolfmux Map", action: #selector(showAbout(_:)), keyEquivalent: "")
        #if WOLFMUX_RELEASE
        ReleaseUpdateMenu.shared.addItems(to: app)
        #endif
        app.addItem(.separator())
        app.addItem(withTitle: "Settings…", action: #selector(showSettings(_:)), keyEquivalent: ",")
        app.addItem(withTitle: "Set Up Touch ID…", action: #selector(setUpTouch(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Wolfmux Map", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit Wolfmux Map", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Answers to Confirm…", action: #selector(openAnswers(_:)), keyEquivalent: "")
        view.addItem(withTitle: "Reload", action: #selector(reloadMap(_:)), keyEquivalent: "r")
        view.addItem(.separator())
        let fullScreen = view.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fullScreen.keyEquivalentModifierMask = [.control, .command]
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        for menu in [app, edit, view, window] {
            let item = NSMenuItem()
            item.submenu = menu
            bar.addItem(item)
        }
        return bar
    }
}
