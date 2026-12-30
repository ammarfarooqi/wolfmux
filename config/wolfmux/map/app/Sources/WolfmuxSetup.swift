import AppKit

/// How the person gets the Wolfmux this app needs: one command for the terminal, to copy. The app never runs it.
struct WolfmuxSetup: Equatable {
    let isUpdate: Bool
    let command: String

    private static let formula = "ammarfarooqi/wolfmux/wolfmux"
    /// What the formula says to run after it, for the files in the home folder. Homebrew does not say it
    /// again when the formula itself is up to date already.
    private static let intoHome = "bash \"$(brew --prefix wolfmux)/libexec/install.sh\""
    /// Installs the newest release, and updates a Wolfmux that did not come from Homebrew.
    private static let script = "curl -fsSL https://raw.githubusercontent.com/ammarfarooqi/wolfmux/main/get.sh | bash"

    /// `homebrew` is where Homebrew can be, on both kinds of Mac. Made up in the checks only.
    static func find(home: String, homebrew: [String] = ["/opt/homebrew", "/usr/local"]) -> WolfmuxSetup {
        let has = FileManager.default.fileExists(atPath:)
        let isThere = ["lib/common.sh", "map/server.py"].contains { has("\(home)/.config/wolfmux/\($0)") }
        if homebrew.contains(where: { has($0 + "/opt/wolfmux") }) {
            // "brew upgrade" alone looks for a new release once a day only. Until then it calls the old one current.
            return WolfmuxSetup(isUpdate: true, command: "brew update && brew upgrade \(formula) && \(intoHome)")
        }
        if !isThere, homebrew.contains(where: { has($0 + "/bin/brew") }) {
            return WolfmuxSetup(isUpdate: false, command: "brew install \(formula) && \(intoHome)")
        }
        return WolfmuxSetup(isUpdate: isThere, command: script)
    }
}

/// The command under a text that has one, to read, to select, and to copy with its button.
final class CommandField: NSTextField {
    static let copyTitle = "Copy Command"
    static let copiedTitle = "Copied"
    private static let width: CGFloat = 400
    /// Made up in the checks only.
    private var pasteboard = NSPasteboard.general

    static func of(_ command: String, pasteboard: NSPasteboard = .general) -> CommandField {
        let field = CommandField(wrappingLabelWithString: command)
        field.pasteboard = pasteboard
        field.isSelectable = true
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.preferredMaxLayoutWidth = width
        field.setAccessibilityLabel("Command for Terminal")
        field.frame.size = NSSize(width: width, height: field.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        return field
    }

    /// In an alert this takes the place of the button's own action, which would close the alert.
    func connect(_ button: NSButton) {
        button.title = CommandField.copyTitle
        button.target = self
        button.action = #selector(copyCommand(_:))
        button.keyEquivalent = "\r"
    }

    @objc private func copyCommand(_ sender: NSButton) {
        pasteboard.clearContents()
        guard pasteboard.setString(stringValue, forType: .string) else { return }
        sender.title = CommandField.copiedTitle
    }
}
