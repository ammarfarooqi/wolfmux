import AppKit

/// Whether the person is there. The page cannot influence any of it.
@MainActor
protocol Presence: AnyObject {
    /// The map window is in front and a real key, click, scroll or paste reached it just now.
    var isActing: Bool { get }
    /// The Mac is not locked, and this account is the one on the screen.
    var isScreenOpen: Bool { get }
    /// Whether the person pressed something in the map just now. Each press answers yes once.
    func takePress() -> Bool
    /// The person has just proven who they are: that counts as an act for the next terminal, and for no other.
    func allowOneOpening()
    func takeOpening() -> Bool
}

/// Something that counts once, and only for a short time.
struct OneTime {
    let seconds: TimeInterval
    private var since: TimeInterval?

    init(seconds: TimeInterval) { self.seconds = seconds }

    mutating func begin(_ now: TimeInterval) { since = now }

    mutating func take(_ now: TimeInterval) -> Bool {
        defer { since = nil }
        guard let since else { return false }
        return now >= since && now - since <= seconds
    }
}

@MainActor
final class PersonAtWindow: Presence {
    static let actSeconds: TimeInterval = 10
    /// The page answers a press with its question at once; the rest is room for a busy Mac.
    static let pressSeconds: TimeInterval = 2
    private static let pressKeys: Set<UInt16> = [36, 49, 76]  // Return, Space, Enter.
    /// The page opens the screen at once after the proof.
    static let openingSeconds: TimeInterval = 5
    /// Not the mere moving of the pointer: it says nothing about wanting to type.
    static let acts: NSEvent.EventTypeMask = [
        .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .leftMouseDragged, .scrollWheel,
    ]
    private weak var window: NSWindow?
    private var lastAct: TimeInterval?
    private var press = OneTime(seconds: PersonAtWindow.pressSeconds)
    private var opening = OneTime(seconds: PersonAtWindow.openingSeconds)
    private var monitor: Any?
    private var menuWatch: NSObjectProtocol?
    private let madeUpFront: (() -> Bool)?

    /// `isInFront` is made up in the checks only: their window must not come to the front.
    init(window: NSWindow, isInFront: (() -> Bool)? = nil) {
        self.window = window
        madeUpFront = isInFront
        monitor = NSEvent.addLocalMonitorForEvents(matching: PersonAtWindow.acts) { [weak self] event in
            MainActor.assumeIsolated { self?.saw(event) }
            return event
        }
        // Paste from the Edit menu: its click never reaches the window.
        menuWatch = NotificationCenter.default.addObserver(
            forName: NSMenu.didSendActionNotification, object: nil, queue: .main
        ) { [weak self] note in
            let item = note.userInfo?["MenuItem"] as? NSMenuItem
            guard item?.action == #selector(NSText.paste(_:)) else { return }
            MainActor.assumeIsolated { if self?.window?.isKeyWindow == true { self?.act() } }
        }
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let menuWatch { NotificationCenter.default.removeObserver(menuWatch) }
    }

    func saw(_ event: NSEvent) {
        guard let window, event.window === window else { return }
        act()
        if PersonAtWindow.isPress(event, in: window.contentView) { press.begin(now) }
    }

    /// The mouse button let go on the page, or Return or Space: what presses a button. Nothing else asks for a proof.
    static func isPress(_ event: NSEvent, in page: NSView?) -> Bool {
        switch event.type {
        case .leftMouseUp:
            return page.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
        case .keyDown:
            return pressKeys.contains(event.keyCode) && !event.isARepeat
                && event.modifierFlags.isDisjoint(with: [.command, .control, .option])
        default:
            return false
        }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func act() { lastAct = now }

    private var isInFront: Bool { madeUpFront?() ?? (NSApp.isActive && window?.isKeyWindow == true && isScreenOpen) }

    func takePress() -> Bool {
        let isFresh = press.take(now)  // Used up in any case.
        return isFresh && isInFront
    }

    func allowOneOpening() { opening.begin(now) }

    /// Not only in front: the window comes back to the front a moment after the system's prompt has gone.
    func takeOpening() -> Bool {
        let isFresh = opening.take(now)
        return isFresh && isScreenOpen
    }

    var isActing: Bool {
        isInFront && PersonAtWindow.isRecent(lastAct, now: now)
    }

    static func isRecent(_ act: TimeInterval?, now: TimeInterval) -> Bool {
        guard let act else { return false }
        return now >= act && now - act <= actSeconds
    }

    var isScreenOpen: Bool { PersonAtWindow.isScreenOpenNow() }

    nonisolated static func isScreenOpenNow() -> Bool { isOpen(CGSessionCopyCurrentDictionary() as? [String: Any]) }

    /// Anything unclear counts as locked.
    nonisolated static func isOpen(_ session: [String: Any]?) -> Bool {
        guard let session, session[kCGSessionOnConsoleKey as String] as? Bool == true else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool != true
    }
}
