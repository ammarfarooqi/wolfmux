import AppKit

/// Asks the person for one agent's terminal: a sheet with the server's words, one click, one touch.
@MainActor
final class TerminalSheet: NSObject {
    enum State: Equatable { case closed, reading, waiting, touching }

    enum End: Equatable {
        case open, cancelled
        case failed(String)
        case setup(String)
    }

    private static let secondsBeforeClick = 1.5
    /// A question that ends sooner could end under the finger.
    private static let enoughSeconds = 20.0
    private static let warning = """
        Touch only if you pressed the button on the map just now. The prompt must show the same code. \
        Never touch for a prompt you did not just ask for.
        """

    let window: NSWindow
    private(set) var state = State.closed
    var isScreenOpen: () -> Bool = { PersonAtWindow.isScreenOpenNow() }
    private let rights: TerminalRights
    private let signer: (String, TouchStop) throws -> AnswerSigner
    private var stop = TouchStop()
    /// Counts every question and every interruption, so that late work of an older one does nothing.
    private var turn = 0
    private var click: CheckedContinuation<Bool, Never>?
    private let heading = NSTextField(labelWithString: "")
    private let code = NSTextField(labelWithString: "")
    private let details = NSTextField(wrappingLabelWithString: "")
    private let caution = NSTextField(wrappingLabelWithString: TerminalSheet.warning)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let openButton = NSButton(title: "Open with Touch ID", target: nil, action: nil)
    private let closeButton = NSButton(title: "Not Now", target: nil, action: nil)

    var canConfirm: Bool { openButton.isEnabled }
    var shownText: String { details.stringValue }
    var shownCode: String { code.stringValue }

    init(rights: TerminalRights, signer: @escaping (String, TouchStop) throws -> AnswerSigner) {
        self.rights = rights
        self.signer = signer
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340),
                          styleMask: [.titled], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        layOut()
    }

    /// One question at a time. It returns when the terminal may be opened, or when it stays closed.
    func ask(_ wish: TerminalWish, over parent: NSWindow?) async -> End {
        guard state == .closed else { return .failed("Another question of Wolfmux Map is still open.") }
        turn += 1
        let turn = turn
        stop = TouchStop()
        state = .reading
        let end = await answer(to: wish, over: parent, turn)
        if self.turn == turn { close() }
        return self.turn == turn ? end : .cancelled
    }

    private func answer(to wish: TerminalWish, over parent: NSWindow?, _ turn: Int) async -> End {
        do {
            let asked = try TerminalQuestion(await rights.question(for: wish), for: wish)
            guard self.turn == turn else { return .cancelled }
            show(asked, over: parent, turn)
            guard await withCheckedContinuation({ click = $0 }), self.turn == turn else { return .cancelled }
            guard asked.question.secondsLeft() >= TerminalSheet.enoughSeconds else {
                return .failed("You took too long, so this question has ended. Press the button again.")
            }
            let signature = try await touch(asked)
            // The Mac may have been locked under the prompt.
            guard self.turn == turn, isScreenOpen() else { return .cancelled }
            try await rights.answer(asked.question.id, signature: signature)
            return .open
        } catch let problem as TerminalProblem {
            return problem.code == "setup" ? .setup(problem.text) : .failed(problem.text)
        } catch {
            return .failed("The terminal stays closed. " + ((error as? TouchProblem)?.text ?? "The map did not answer. Try again."))
        }
    }

    private func touch(_ asked: TerminalQuestion) async throws -> Data {
        state = .touching
        openButton.isEnabled = false
        message.stringValue = "Waiting for your finger. The prompt must show \(asked.question.code)."
        let signer = signer, stop = stop
        return try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result {
                    try signer(asked.question.key, stop).sign(asked.question.message, reason: asked.reason)
                })
            }
        }
    }

    @objc func confirm(_ sender: Any?) {
        guard state == .waiting, canConfirm else { return }
        openButton.isEnabled = false
        answerClick(true)
    }

    @objc func cancel(_ sender: Any?) { interrupt() }

    /// The prompt and the sheet go, and a touch that is on its way opens nothing.
    func interrupt() {
        guard state != .closed else { return }
        turn += 1
        stop.stop()
        close()
        answerClick(false)
    }

    private func answerClick(_ isYes: Bool) {
        let waiting = click
        click = nil
        waiting?.resume(returning: isYes)
    }

    private func show(_ asked: TerminalQuestion, over parent: NSWindow?, _ turn: Int) {
        heading.stringValue = asked.access == .read ? "Open this terminal to read?" : "Open this terminal to read and type?"
        code.stringValue = asked.question.code
        details.stringValue = asked.text
        message.stringValue = ""
        openButton.isEnabled = false
        state = .waiting
        window.setContentSize(window.contentView?.fittingSize ?? window.frame.size)
        parent?.beginSheet(window)
        // A click that was meant for the map must not land on the button.
        DispatchQueue.main.asyncAfter(deadline: .now() + TerminalSheet.secondsBeforeClick) { [weak self] in
            guard let self, self.turn == turn, self.state == .waiting else { return }
            self.openButton.isEnabled = true
        }
    }

    private func close() {
        state = .closed
        openButton.isEnabled = false
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
    }

    private func layOut() {
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        code.font = .monospacedSystemFont(ofSize: 24, weight: .bold)
        code.setAccessibilityLabel("Code of this question")
        details.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        details.isSelectable = false
        caution.font = .systemFont(ofSize: 13)
        message.font = .systemFont(ofSize: 13, weight: .medium)
        openButton.target = self
        openButton.action = #selector(confirm(_:))
        closeButton.target = self
        closeButton.action = #selector(cancel(_:))
        closeButton.keyEquivalent = "\u{1b}"
        // No key for the open button: the sheet can open while somebody is typing on the map.
        let top = NSStackView(views: [heading, NSView(), code])
        let buttons = NSStackView(views: [NSView(), closeButton, openButton])
        let rows = [top, details, caution, message, buttons]
        let all = NSStackView(views: rows)
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 14
        all.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 20, right: 22)
        for row in rows { row.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -44).isActive = true }
        all.widthAnchor.constraint(equalToConstant: 520).isActive = true
        window.contentView = all
        window.initialFirstResponder = closeButton
    }
}
