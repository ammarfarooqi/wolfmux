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
            return WolfmuxSetup(isUpdate: true, command: "brew upgrade \(formula) && \(intoHome)")
        }
        if !isThere, homebrew.contains(where: { has($0 + "/bin/brew") }) {
            return WolfmuxSetup(isUpdate: false, command: "brew install \(formula) && \(intoHome)")
        }
        return WolfmuxSetup(isUpdate: isThere, command: script)
    }
}

/// The command under a text that has one, to read and to select.
@MainActor
enum CommandCopy {
    static let title = "Copy Command"
    static let done = "Copied"
    static let width: CGFloat = 400

    static func field(_ command: String) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: command)
        field.isSelectable = true
        field.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.preferredMaxLayoutWidth = width
        field.setAccessibilityLabel("Command for Terminal")
        field.frame.size = NSSize(width: width, height: field.sizeThatFits(NSSize(width: width, height: .greatestFiniteMagnitude)).height)
        return field
    }

    static func copy(_ command: String, to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
    }
}
