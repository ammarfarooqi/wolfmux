import AppKit

/// What the person reads and copies when Wolfmux is missing or too old. Nothing is shown on a screen, and
/// the clipboard of the Mac stays as it is.
@MainActor
func checkNeeds(home: String, homebrew: String, pictures: String) -> Never {
    let setup = WolfmuxSetup.find(home: home, homebrew: [homebrew])
    let end = ServerCommand.Refusal.needsWolfmux(setup).end
    let alert = AppDelegate.refusal(end)
    alert.window.appearance = NSAppearance(named: .aqua)  // The picture has no background: dark text shows on it.
    alert.layout()
    guard let field = alert.accessoryView as? NSTextField, field.isSelectable else { fail("the command cannot be selected") }
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    CommandCopy.copy(setup.command, to: board)
    guard board.string(forType: .string) == field.stringValue else { fail("the copied command is not the shown one") }

    guard let line = try? Channel.open() else { fail("no channel") }
    let map = MapWindow(channel: line.channel, presence: MadeUpPresence())
    map.window.setContentSize(NSSize(width: 720, height: 480))
    map.serverStopped(MapServerProcess.end(status: 2, crashed: false, isInstalled: true, hasTools: true, setup: setup))
    guard map.notice == end.whole, map.button?.title == CommandCopy.title else { fail("the window says \(map.notice ?? "nothing")") }
    do {
        try savePicture(of: alert.window, to: "\(pictures)/alert.png")
        try savePicture(of: map.window, to: "\(pictures)/window.png")
    } catch { fail("\(error)") }
    print("\(alert.messageText)\n\(alert.informativeText)\n\(field.stringValue)\n\(alert.buttons.map(\.title).joined(separator: " | "))")
    exit(0)
}
