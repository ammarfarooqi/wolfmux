import AppKit

/// Makes the key and says how to enroll it. The app alone cannot: only a person at a terminal who
/// types the word can give the key any power.
@MainActor
struct TouchSetup {
    static let explanation = """
        Touch ID can take the place of the word you type in a terminal. One touch sends one list of answers. \
        Answers about production, money, deleting or passwords and keys each need a touch of their own.

        Never touch the sensor for a prompt you did not just ask for. Any program on this Mac can show \
        such a prompt. The real one shows the same code as the list in this app.

        The app now makes a key that only your finger can use. It does nothing until you confirm it in a \
        terminal with the word. After a change of your fingerprints you have to do this again.
        """

    let commands: TouchCommands

    func run() {
        guard ask("Set up Touch ID", TouchSetup.explanation, buttons: ["Make Key", "Cancel"]) else { return }
        do {
            let name = try TouchKey.make(in: commands.keyFolder)
            let copy = ask("Now confirm the key in a terminal", TouchSetup.nextStep(name: name, command: commands.enrollCommand),
                           buttons: ["Copy Command", "Done"])
            guard copy else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(commands.enrollCommand, forType: .string)
        } catch {
            _ = ask("Touch ID is not set up", (error as? TouchProblem)?.text ?? "\(error)", buttons: ["OK"])
        }
    }

    static func nextStep(name: String, command: String) -> String {
        "Type this in your own terminal:\n\n\(command)\n\nIt must show this key. If it shows another one, stop:\n\n\(name)"
    }

    private func ask(_ title: String, _ text: String, buttons: [String]) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        buttons.forEach { alert.addButton(withTitle: $0) }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
