import AppKit

/// The whole answer list in native text, and the button that asks for the finger. Nothing here
/// comes from the page: the page can only make the app look whether a list waits.
@MainActor
final class TouchSheet: NSObject {
    enum State: Equatable { case empty, reading, waiting, sending, ended }

    static let warning = "Touch the sensor only when the prompt shows this same code. "
        + "Never touch for a prompt you did not just ask for."
    private static let wordStillWorks = "The word in a terminal still works: teamctl map confirm"
    /// teamctl takes the signature for each answer for that long (SENDING in touch.py).
    static let maybeSent = "Some answers may have been sent, and the rest may still be sent for about 10 minutes. "
        + "Look at the map before you try again."
    /// A list opened longer ago gets a new number first, so that the touch is not too late.
    private static let enoughSeconds = 45.0
    /// A new list cannot be confirmed by a click that was meant for the one before it.
    private static let secondsBeforeClick = 1.5

    let window: NSWindow
    private(set) var state = State.empty
    private(set) var question: TouchQuestion?
    private var body = ""
    /// Counts up at each close, so that an answer to an older look shows nothing.
    private var turn = 0
    private let commands: TouchCommands
    private let signer: (String) throws -> AnswerSigner
    private let heading = NSTextField(labelWithString: "")
    private let code = NSTextField(labelWithString: "")
    private let list = NSTextView()
    private let caution = NSTextField(wrappingLabelWithString: TouchSheet.warning)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    /// Whether the last line of this list has been on screen.
    private(set) var sawTheEnd = false
    private var isHeld = false
    private var note = ""
    private let confirmButton = NSButton(title: "Confirm with Touch ID", target: nil, action: nil)
    private let closeButton = NSButton(title: "Not Now", target: nil, action: nil)

    init(commands: TouchCommands, signer: ((String) throws -> AnswerSigner)? = nil) {
        self.commands = commands
        self.signer = signer ?? { try TouchKey.load($0, from: commands.keyFolder) }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 520),
                          styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 380)
        layOut()
        // Scrolling moves the bounds of the clip view; a larger sheet changes its frame.
        let clip = scroll.contentView
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for change in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(looked(_:)), name: change, object: clip)
        }
    }

    var canConfirm: Bool { state == .waiting && confirmButton.isEnabled }
    var status: String { message.stringValue }
    var shownText: String { list.string }
    var shownCode: String { code.stringValue }

    /// Look for a waiting list. `quietly`: show nothing when there is none or it cannot be read.
    func open(over parent: NSWindow?, quietly: Bool) {
        // The page can call this at any time (`quietly`): it must change nothing on screen, neither a
        // list somebody is reading nor what came of the last one. Only a closed sheet is .empty.
        guard state == .empty || (state == .ended && !quietly) else { return }
        look { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let found?): self.show(found, note: "")
            case .success(nil): if quietly { return self.set(.empty, note: "") }; self.end("No answer list waits. Prepare one on the map first.")
            case .failure(let problem): if quietly { return self.set(.empty, note: "") }; self.end(problem.text + "\n" + TouchSheet.wordStillWorks)
            }
            if let parent, self.window.sheetParent == nil { parent.beginSheet(self.window) }
        }
    }

    /// A person who pressed the button on the page is told when there is nothing to show. A script is not, and
    /// neither of them changes a sheet that is on screen.
    func openFromPage(over parent: NSWindow?, isPressed: Bool) {
        guard state == .empty else { return }
        open(over: parent, quietly: !isPressed)
    }

    @objc func confirm(_ sender: Any?) {
        guard canConfirm, let question else { return }
        guard question.secondsLeft() < TouchSheet.enoughSeconds else { return askForTouch(question) }
        look { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let fresh?) where fresh.id == question.id && fresh.body == question.body:
                self.show(fresh, note: "")
                self.askForTouch(fresh)
            case .success(let fresh?): self.show(fresh, note: "The list has changed. Read it again.")
            case .success(nil): self.end("This list is no longer waiting. Nothing was sent.")
            case .failure(let problem): self.end(problem.text + "\n" + TouchSheet.wordStillWorks)
            }
        }
    }

    /// What the system's prompt says after "Wolfmux Map is trying to".
    static func reason(count: Int, code: String) -> String {
        "send \(answers(count)) as you. Code \(code)"
    }

    private static func answers(_ count: Int) -> String { count == 1 ? "1 answer" : "\(count) answers" }

    private func askForTouch(_ question: TouchQuestion) {
        set(.sending, note: "Waiting for your finger. The prompt must show \(question.code).")
        let commands = commands, signer = signer
        inBackground {
            let reason = TouchSheet.reason(count: try question.shown().count, code: question.code)
            let signature = try signer(question.key).sign(question.message, reason: reason)
            return try commands.answer(question.id, signature: signature)
        } then: { [weak self] result in
            switch result {
            case .success(let said): self?.showNext(after: said)
            // The number may be used up, so the next click needs a new one.
            case .failure(let problem):
                self?.end(problem.text + "\n" + (problem.maybeSent
                    ? TouchSheet.maybeSent
                    : TouchSheet.wordStillWorks))
            }
        }
    }

    /// Risky answers have a list each, so another one may wait already.
    private func showNext(after said: String) {
        look { [weak self] result in
            if case .success(let next?) = result { self?.show(next, note: said + "\nAnother list waits.") } else { self?.end(said) }
        }
    }

    private func look(then: @escaping (Result<TouchQuestion?, TouchProblem>) -> Void) {
        set(.reading, note: "Reading the list…")
        let commands = commands, turn = turn
        inBackground({ try commands.question() }) { [weak self] result in
            if self?.turn == turn { then(result) }
        }
    }

    private func inBackground<Value>(
        _ work: @escaping () throws -> Value, then: @escaping (Result<Value, TouchProblem>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result(catching: work).mapError { $0 as? TouchProblem ?? TouchProblem("\($0)") }
            DispatchQueue.main.async { then(result) }
        }
    }

    private func show(_ question: TouchQuestion, note: String) {
        guard let shown = try? question.shown() else { return end("Wolfmux answered with something this app cannot read.") }
        self.question = question
        heading.stringValue = "Send \(TouchSheet.answers(shown.count)) as you?"
        code.stringValue = question.code
        let isNew = question.body != body
        if isNew {
            body = question.body
            list.string = shown.text
            list.scrollToBeginningOfDocument(nil)
        }
        set(.waiting, note: note)
        if isNew { holdTheButton() }
        self.note = note
        lookForTheEnd()
    }

    func scrollToEnd() { list.scrollToEndOfDocument(nil) }

    @objc private func looked(_ notification: Notification) {
        if state == .waiting { lookForTheEnd() }
    }

    /// An answer below the edge must not be sent by somebody who never saw that it is there.
    private func lookForTheEnd() {
        if !sawTheEnd {
            window.contentView?.layoutSubtreeIfNeeded()
            if let container = list.textContainer { list.layoutManager?.ensureLayout(for: container) }
            sawTheEnd = scroll.contentView.documentVisibleRect.maxY >= list.frame.maxY - 1
            message.stringValue = [note, sawTheEnd ? "" : "Scroll to the end of the list to confirm it."]
                .filter { !$0.isEmpty }.joined(separator: "\n")
        }
        confirmButton.isEnabled = sawTheEnd && !isHeld
    }

    private func holdTheButton() {
        isHeld = true
        sawTheEnd = false
        let shown = body, turn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + TouchSheet.secondsBeforeClick) { [weak self] in
            guard let self, self.turn == turn, self.state == .waiting, self.body == shown else { return }
            self.isHeld = false
            self.confirmButton.isEnabled = self.sawTheEnd
        }
    }

    private func end(_ text: String) {
        question = nil
        body = ""
        heading.stringValue = "Answers from the map"
        code.stringValue = ""
        list.string = ""
        set(.ended, note: text)
    }

    private func set(_ state: State, note: String) {
        self.state = state
        message.stringValue = note
        confirmButton.isEnabled = state == .waiting
        closeButton.isEnabled = state != .sending
        closeButton.title = state == .ended ? "Done" : "Not Now"
        caution.isHidden = code.stringValue.isEmpty
    }

    @objc private func close(_ sender: Any?) {
        turn += 1
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
        end("")
        set(.empty, note: "")
    }

    private func layOut() {
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        code.font = .monospacedSystemFont(ofSize: 28, weight: .bold)
        code.setAccessibilityLabel("Code of this list")
        caution.font = .systemFont(ofSize: 13)
        message.font = .systemFont(ofSize: 13, weight: .medium)
        list.isEditable = false
        list.isRichText = false
        list.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        list.textContainerInset = NSSize(width: 10, height: 10)
        list.isVerticallyResizable = true
        list.autoresizingMask = [.width]
        list.setAccessibilityLabel("The answers to send")
        scroll.documentView = list
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        confirmButton.target = self
        confirmButton.action = #selector(confirm(_:))
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.keyEquivalent = "\u{1b}"
        // No key for the confirm button: the sheet can open while somebody is typing on the map.
        let top = NSStackView(views: [heading, NSView(), code])
        let buttons = NSStackView(views: [NSView(), closeButton, confirmButton])
        let all = NSStackView(views: [top, scroll, caution, message, buttons])
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 14
        all.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 20, right: 22)
        for row in [top, scroll, caution, message, buttons] {
            row.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -44).isActive = true
        }
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = all
        window.initialFirstResponder = list
    }
}
