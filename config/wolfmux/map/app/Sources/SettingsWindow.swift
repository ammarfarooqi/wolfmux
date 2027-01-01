import AppKit
import SwiftUI

/// The app's settings: one window, made when it is first asked for. Only the menu and the sign in the
/// title bar open it. It has no web view, and the page of the map has no way to it.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    private static let windowName = "Settings"
    let window: NSWindow
    let store: SettingsStore
    private let typing: TypingSwitch

    init(typing: TypingSwitch, source: SettingsSource, writer: SettingsWriter, github: GitHubRepositories = NoRepositories(),
         mapPreferences: SettingsMapPreferences? = nil) {
        self.typing = typing
        store = SettingsStore(source: source, writer: writer, github: github, mapPreferences: mapPreferences)
        window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsLayout.window),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init()
        let content = NSHostingView(rootView: SettingsWindowView(store: store, typing: typing))
        content.sizingOptions = .minSize
        window.contentView = content
        window.title = SettingsWords.title
        window.contentMinSize = SettingsLayout.smallest
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
    }

    /// `section` when the way in was about one thing.
    func show(_ section: SettingsSection? = nil) {
        if !window.isVisible {
            window.setFrameUsingName(SettingsWindow.windowName)
            window.setFrameAutosaveName(SettingsWindow.windowName)
        }
        if let section {
            store.search = ""
            store.section = section
        }
        Task { await typing.refresh() }
        Task { await store.open() }
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) { store.close() }
}
