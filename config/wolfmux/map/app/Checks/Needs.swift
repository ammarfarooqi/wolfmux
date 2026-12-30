import AppKit

/// What the person reads and copies when Wolfmux is missing or too old. Nothing is shown on a screen, and
/// the clipboard of the Mac stays as it is.
@MainActor
func checkNeeds(home: String, homebrew: String, pictures: String) -> Never {
    let setup = WolfmuxSetup.find(home: home, homebrew: [homebrew])
    let end = ServerCommand.Refusal.needsWolfmux(setup).end
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let alert = AppDelegate.refusal(end, pasteboard: board)
    alert.window.appearance = NSAppearance(named: .aqua)  // The picture has no background: dark text shows on it.
    alert.layout()
    guard let field = alert.accessoryView as? NSTextField, field.isSelectable else { fail("the command cannot be selected") }
    guard let line = try? Channel.open() else { fail("no channel") }
    let map = MapWindow(channel: line.channel, presence: MadeUpPresence())
    map.pasteboard = board
    map.window.setContentSize(NSSize(width: 720, height: 480))
    map.serverStopped(MapServerProcess.end(status: 2, crashed: false, isInstalled: true, hasTools: true, setup: setup))
    guard map.notice == end.whole, map.button?.title == CommandField.copyTitle else { fail("the window says \(map.notice ?? "nothing")") }
    do {
        try savePicture(of: alert.window, to: "\(pictures)/alert.png")
        try savePicture(of: map.window, to: "\(pictures)/window.png")
    } catch { fail("\(error)") }
    print("\(alert.messageText)\n\(alert.informativeText)\n\(field.stringValue)\n\(alert.buttons.map(\.title).joined(separator: " | "))")

    pressCopy(in: alert, board: board, wanted: setup.command)
    board.clearContents()
    guard let copy = map.button, copy.keyEquivalent == "\r" else { fail("Return does not press the button of the window") }
    copy.performClick(nil)
    expectCopied(setup.command, copy, board, "window")
    print("copied")
    exit(0)
}

@MainActor
private func expectCopied(_ command: String, _ button: NSButton, _ board: NSPasteboard, _ place: String) {
    let copied = board.string(forType: .string)
    guard copied == command else { fail("the \(place) copied \(copied ?? "nothing")") }
    guard button.title == CommandField.copiedTitle else { fail("the \(place) does not say that it copied") }
}

/// The alert as the app runs it, but fully transparent. Copying must leave it open; Quit must close it.
@MainActor
private func pressCopy(in alert: NSAlert, board: NSPasteboard, wanted: String) {
    alert.window.alphaValue = 0
    alert.window.ignoresMouseEvents = true
    func later(_ seconds: TimeInterval, _ work: @escaping @MainActor () -> Void) {
        RunLoop.main.add(Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated(work) }, forMode: .modalPanel)
    }
    var wasOpenAfterCopy = false
    later(0.2) { alert.buttons[0].performClick(nil) }
    later(0.7) {
        wasOpenAfterCopy = NSApp.modalWindow === alert.window && alert.window.isVisible
        alert.buttons[1].performClick(nil)
    }
    let answer = alert.runModal()
    guard wasOpenAfterCopy, answer == .alertSecondButtonReturn else { fail("copying closed the alert") }
    expectCopied(wanted, alert.buttons[0], board, "alert")
}
