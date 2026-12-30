import AppKit

/// What the About window says: which build this is, and from which commit.
struct About {
    let title: String
    #if WOLFMUX_RELEASE
    static let note = "It shows your real agents, through the Wolfmux that is installed for this account."
    private static let kind = "Release build"
    #else
    static let note = "It shows your real agents. The server, the page and teamctl are the copies inside this app, not the installed Wolfmux."
    private static let kind = "Trial build"
    #endif

    init(bundle: Bundle) {
        title = "\(About.kind) \(bundle.object(forInfoDictionaryKey: "WolfmuxCommit") as? String ?? "unknown")"
    }

    var panel: [NSApplication.AboutPanelOptionKey: Any] {
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        let text = NSMutableAttributedString(string: title + "\n", attributes: [
            .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.labelColor, .paragraphStyle: centered,
        ])
        text.append(NSAttributedString(string: About.note, attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: centered,
        ]))
        return [.credits: text]
    }
}
