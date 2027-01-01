import AppKit

/// One act in native text, whole, and the button that asks for the finger. All that stands here comes from teamctl,
/// out of the bytes that are signed. The page can only cause the question.
@MainActor
final class ActSheet: NSObject {
    enum State: Equatable { case empty, reading, waiting, signing, sending, ended }
    /// The one place that signs. It runs off the main thread and may wait for a finger.
    typealias Signer = @Sendable (ActQuestion, ActKind, _ reason: String) throws -> Data

    static let notKnown = "Wolfmux began this and does not know how it ended. Look at the map before you try again. "
        + "Nothing is repeated by itself."
    /// An older question gets a new number first, so that the touch is not too late.
    private static let enoughSeconds = 45.0
    /// A new question cannot be confirmed by a click that was meant for the one before it.
    private static let secondsBeforeClick = 1.5

    let window: NSWindow
    private(set) var state = State.empty
    private(set) var question: ActQuestion?
    /// Whether the last line of this text has been on screen.
    private(set) var sawTheEnd = false
    private let commands: ActCommands
    private let signer: Signer
    private var request: ActRequest?
    private var folder: String?
    private var reply: CheckedContinuation<ActWord, Never>?
    /// Counts up at each question and each close, so that an answer to an older one shows nothing.
    private var turn = 0
    private var isHeld = false
    private var note = ""
    /// Every role that had to be ticked so far: teamctl names only those that are not ticked yet.
    private var roles: [String] = []
    private var ticked: Set<String> = []

    private let heading = NSTextField(labelWithString: "")
    private let code = NSTextField(labelWithString: "")
    private let text = NSTextView()
    private let ticks = NSStackView()
    private let caution = NSTextField(wrappingLabelWithString: TouchSheet.warning)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let scroll = NSScrollView()
    private let confirmButton = NSButton(title: "Confirm with Touch ID", target: nil, action: nil)
    private let closeButton = NSButton(title: "Not Now", target: nil, action: nil)

    init(commands: ActCommands, signer: Signer? = nil) {
        self.commands = commands
        let keyFolder = commands.touch.keyFolder
        self.signer = signer ?? { question, kind, reason in
            try TouchKey.load(question.key, from: keyFolder).sign(question.message(kind), reason: reason)
        }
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

    var isOpen: Bool { state != .empty }
    var canConfirm: Bool { state == .waiting && confirmButton.isEnabled }
    var canClose: Bool { closeButton.isEnabled }
    var status: String { message.stringValue }
    var shownText: String { text.string }
    var shownCode: String { code.stringValue }
    var shownTicks: [NSButton] { ticks.arrangedSubviews.compactMap { $0 as? NSButton } }

    /// Shows one request and returns the word for the page: when something came of it, or when the person closes the
    /// sheet. What is on screen is never covered or changed by another request.
    func ask(_ request: ActRequest, folder: String?, over parent: NSWindow?) async -> ActWord {
        guard state == .empty else { return .busy }
        self.request = request
        self.folder = folder
        heading.stringValue = request.kind.heading
        look { [weak self] in self?.show($0, note: "") }
        present(over: parent)
        return await withCheckedContinuation { reply = $0 }
    }

    /// Not inside ask(): there Swift would take the beginSheet that waits for the end of the sheet.
    private func present(over parent: NSWindow?) { parent?.beginSheet(window) }

    @objc func confirm(_ sender: Any?) {
        guard canConfirm, let question else { return }
        guard question.secondsLeft() < ActSheet.enoughSeconds else { return askForTouch(question) }
        look { [weak self] fresh in
            guard let self else { return }
            let isSame = fresh.body == question.body
            self.show(fresh, note: isSame ? "" : "This has changed. Read it again.")
            if isSame, self.state == .waiting { self.askForTouch(fresh) }
        }
    }

    private func askForTouch(_ question: ActQuestion) {
        guard let kind = request?.kind else { return }
        let code = question.code(kind), commands = commands, signer = signer, turn = turn
        set(kind == .capture ? .signing : .sending, note: "Waiting for your finger. The prompt must show \(code).")
        inBackground({ try signer(question, kind, kind.reason(code: code)) }) { [weak self] result in
            guard let self, self.turn == turn else { return }
            switch result {
            case .success(let signature):
                if kind == .capture { self.set(.sending, note: self.captureSendingNote) }
                self.inBackground({ commands.answer(question, kind, signature: signature) }) { [weak self] answer in
                    guard let self, self.turn == turn else { return }
                    switch answer {
                    case .success(let outcome): self.end(outcome)
                    case .failure(let problem): self.end(.init(word: .unknown, text: problem.text))
                    }
                }
            // No signature left the app, so the question still waits.
            case .failure(let problem):
                self.note = problem.text + "\nNothing was done."
                self.set(.waiting, note: self.note)
                self.lookForTheEnd()
            }
        }
    }

    /// A new question from teamctl; the one before it is void then.
    private func look(then: @escaping (ActQuestion) -> Void) {
        guard let request else { return }
        turn += 1
        set(.reading, note: "Asking Wolfmux…")
        let commands = commands, people = roles.filter(ticked.contains), folder = folder, turn = turn
        inBackground({ try commands.ask(request, people: people, folder: folder) }) { [weak self] result in
            guard let self, self.turn == turn else { return }
            switch result {
            case .success(let question): then(question)
            case .failure(let problem): self.end(ActCommands.Outcome(word: .refused, text: problem.text))
            }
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

    private func show(_ question: ActQuestion, note: String) {
        guard let shown = question.shown, let kind = request?.kind else {
            return end(ActCommands.Outcome(word: .refused, text: ActQuestion.unreadable))
        }
        let isNew = question.body != self.question?.body
        self.question = question
        code.stringValue = question.code(kind)
        if text.string != shown.text {
            text.string = shown.text
            text.scrollToBeginningOfDocument(nil)
            sawTheEnd = false
        }
        // A person who came to work since the last question is not ticked, whatever was ticked before.
        roles += question.tick.filter { !roles.contains($0) }
        ticked.subtract(question.tick)
        showTicks()
        self.note = note
        set(.waiting, note: note)
        // Also when the hold of the question before this one was not over.
        if isNew || isHeld { holdTheButton() }
        lookForTheEnd()
    }

    private func showTicks() {
        ticks.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for role in roles {
            let box = NSButton(checkboxWithTitle: "Somebody works in \(role). End it anyway.", target: self, action: #selector(tick(_:)))
            box.identifier = NSUserInterfaceItemIdentifier(role)
            box.state = ticked.contains(role) ? .on : .off
            ticks.addArrangedSubview(box)
        }
        ticks.isHidden = roles.isEmpty
    }

    /// The ticks are part of what is signed, so each one makes a new question with a new code.
    @objc private func tick(_ box: NSButton) {
        guard state == .waiting, let role = box.identifier?.rawValue else { return }
        if box.state == .on { ticked.insert(role) } else { ticked.remove(role) }
        look { [weak self] in self?.show($0, note: "") }
    }

    func scrollToEnd() { text.scrollToEndOfDocument(nil) }

    @objc private func looked(_ notification: Notification) {
        if state == .waiting { lookForTheEnd() }
    }

    /// What stands below the edge must not be confirmed by somebody who never saw that it is there.
    private func lookForTheEnd() {
        if !sawTheEnd {
            window.contentView?.layoutSubtreeIfNeeded()
            if let container = text.textContainer { text.layoutManager?.ensureLayout(for: container) }
            sawTheEnd = scroll.contentView.documentVisibleRect.maxY >= text.frame.maxY - 1
        }
        let isTicked = question?.tick.isEmpty ?? false
        message.stringValue = [note, sawTheEnd ? "" : "Scroll to the end of the text to confirm it.",
                               isTicked ? "" : "Somebody is at work in this team. Tick each of them first."]
            .filter { !$0.isEmpty }.joined(separator: "\n")
        confirmButton.isEnabled = sawTheEnd && isTicked && !isHeld
    }

    private func holdTheButton() {
        isHeld = true
        let turn = turn
        DispatchQueue.main.asyncAfter(deadline: .now() + ActSheet.secondsBeforeClick) { [weak self] in
            guard let self, self.turn == turn else { return }
            self.isHeld = false
            if self.state == .waiting { self.lookForTheEnd() }
        }
    }

    private func end(_ outcome: ActCommands.Outcome) {
        clear()
        if let request, request.kind == .capture {
            switch outcome.word {
            case .done:
                let receipt = outcome.text.range(of: #"\Am[0-9]+\z"#, options: .regularExpression) == nil
                    ? "" : " (\(outcome.text))"
                set(.ended, note: "Sent to the \(request.team) lead\(receipt).")
                answer(.done)
                return
            case .partly, .running, .unknown:
                set(.ended, note: CaptureSendOutcome.unconfirmedNotice)
                answer(outcome.word)
                return
            default: break
            }
        }
        let more: String
        switch outcome.word {
        case .done: more = outcome.text.isEmpty ? "Done." : ""
        case .refused: more = "Nothing was done."
        case .running, .unknown: more = ActSheet.notKnown
        default: more = "Look at the map before you try again."
        }
        set(.ended, note: [outcome.text, more].filter { !$0.isEmpty }.joined(separator: "\n"))
        answer(outcome.word)
    }

    /// The page gets one word, once.
    private func answer(_ word: ActWord) {
        let waiting = reply
        reply = nil
        waiting?.resume(returning: word)
    }

    private func clear() {
        question = nil
        code.stringValue = ""
        text.string = ""
        roles = []
        ticked = []
        sawTheEnd = false
        showTicks()
    }

    private func set(_ state: State, note: String) {
        self.state = state
        message.stringValue = note
        confirmButton.isEnabled = false
        closeButton.isEnabled = state != .sending
        closeButton.title = state == .ended ? "Done" : "Not Now"
        shownTicks.forEach { $0.isEnabled = state == .waiting }
        caution.isHidden = code.stringValue.isEmpty
    }

    @objc func close(_ sender: Any?) {
        guard state != .sending else { return }
        turn += 1
        window.sheetParent?.endSheet(window)
        window.orderOut(nil)
        clear()
        request = nil
        folder = nil
        set(.empty, note: "")
        answer(.cancelled)
    }

    private var captureSendingNote: String {
        "Wolfmux is sending this capture with teamctl. This can take up to \(Int(ActCommands.captureSendSeconds)) seconds."
    }

    func prepareCaptureForQuit() -> Bool {
        guard request?.kind == .capture else { return true }
        if state == .sending {
            message.stringValue = captureSendingNote + " You can quit when it finishes."
            return false
        }
        close(nil)
        return true
    }

    private func layOut() {
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        code.font = .monospacedSystemFont(ofSize: 28, weight: .bold)
        code.setAccessibilityLabel("Code of this request")
        caution.font = .systemFont(ofSize: 13)
        message.font = .systemFont(ofSize: 13, weight: .medium)
        text.isEditable = false
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 10, height: 10)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.setAccessibilityLabel("What will be done")
        scroll.documentView = text
        scroll.hasVerticalScroller = true
        scroll.borderType = .lineBorder
        ticks.orientation = .vertical
        ticks.alignment = .leading
        ticks.isHidden = true
        confirmButton.target = self
        confirmButton.action = #selector(confirm(_:))
        closeButton.target = self
        closeButton.action = #selector(close(_:))
        closeButton.keyEquivalent = "\u{1b}"
        // No key for the confirm button: the sheet can open while somebody is typing on the map.
        let top = NSStackView(views: [heading, NSView(), code])
        let buttons = NSStackView(views: [NSView(), closeButton, confirmButton])
        let rows = [top, scroll, ticks, caution, message, buttons]
        let all = NSStackView(views: rows)
        all.orientation = .vertical
        all.alignment = .leading
        all.spacing = 14
        all.edgeInsets = NSEdgeInsets(top: 22, left: 22, bottom: 20, right: 22)
        for row in rows { row.widthAnchor.constraint(equalTo: all.widthAnchor, constant: -44).isActive = true }
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
        window.contentView = all
        window.initialFirstResponder = text
    }
}
