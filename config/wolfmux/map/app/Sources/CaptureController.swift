import AppKit
import SwiftUI

@MainActor
final class CaptureController: NSObject, ObservableObject, NSWindowDelegate {
    typealias Sender = (CaptureSubmission, NSWindow) async -> CaptureSendOutcome
    // Release gates. Permission tests may exercise the capture classes from a
    // separate bundle. The Map itself does not request permissions yet.
    let picturesAvailable = false
    let dictationAvailable = CaptureDictation.enabledForRelease

    @Published var enabled: Bool {
        didSet { defaults.set(enabled, forKey: "capture.enabled"); applyEnabled() }
    }
    @Published var retention: Int {
        didSet { defaults.set(retention, forKey: "capture.days"); cleanLibrary() }
    }
    @Published var key: Int {
        didSet { defaults.set(key, forKey: "capture.key"); registerShortcut() }
    }
    @Published var modifiers: CaptureShortcut.Modifiers {
        didSet { defaults.set(modifiers.rawValue, forKey: "capture.modifiers"); registerShortcut() }
    }
    @Published private(set) var shortcutUnavailable = false
    @Published private(set) var libraryProblem = false
    @Published private(set) var roster: [CaptureRecipient] = []
    @Published private(set) var rosterStatus = ""
    @Published var draft = CaptureDraft()
    @Published private(set) var review: CaptureSubmission?
    @Published private(set) var isSending = false
    @Published var picture: NSImage?
    @Published var notice = ""

    private let defaults: UserDefaults
    private let readRoster: () async throws -> Data
    private let sendReviewed: Sender?
    private let library: CaptureLibrary
    private var float: NSPanel?
    private var composer: NSWindow?
    private var settings: NSWindow?
    private var cleanupTimer: Timer?
    private var rosterTask: Task<Void, Never>?
    private var selecting = false
    private var pendingPicture: Task<Void, Never>?
    private let picturePicker = CapturePicturePicker()
    let dictation = CaptureDictation()
    private lazy var shortcut = CaptureHotKey { [weak self] in
        DispatchQueue.main.async { self?.openComposer() }
    }

    init(
        defaults: UserDefaults = .standard, library: CaptureLibrary = .local,
        sendReviewed: Sender? = nil,
        readRoster: @escaping () async throws -> Data
    ) {
        self.defaults = defaults
        self.library = library
        self.readRoster = readRoster
        self.sendReviewed = sendReviewed
        self.enabled = defaults.bool(forKey: "capture.enabled")
        self.retention = min(90, max(1, defaults.object(forKey: "capture.days") as? Int ?? 7))
        let savedKey = defaults.object(forKey: "capture.key") as? Int ?? CaptureShortcut.defaultKey
        self.key = CaptureShortcut.keys.contains { $0.code == savedKey } ? savedKey : CaptureShortcut.defaultKey
        let savedModifiers = defaults.object(forKey: "capture.modifiers") as? Int
        self.modifiers = savedModifiers.flatMap(CaptureShortcut.Modifiers.init(rawValue:))
            ?? CaptureShortcut.defaultModifiers
        super.init()
    }

    func start() {
        cleanLibrary()
        cleanupTimer = Timer.scheduledTimer(withTimeInterval: 3_600, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.cleanLibrary() }
        }
        applyEnabled()
    }

    func shutdown() {
        cleanupTimer?.invalidate()
        cleanupTimer = nil
        shortcut.unregister()
        resetComposer()
        composer = nil
    }

    func cancelComposer() {
        guard !isSending, composer?.attachedSheet == nil else { return }
        if let composer {
            composer.close()
        } else {
            resetComposer()
        }
    }

    func openSettings() {
        if settings == nil {
            settings = makeWindow(title: "Capture Settings", content: CaptureSettingsView(model: self))
        }
        show(settings)
    }

    func selectRecipient(_ id: [String]?) {
        draft.recipient = roster.first { $0.id == id }
    }

    func saveDefaultRecipient() {
        guard let recipient = draft.recipient else { return }
        defaults.set(recipient.id, forKey: "capture.recipient")
        notice = "Default lead saved."
    }

    func reviewDraft() {
        dictation.stop()
        if let issue = draft.reviewIssue {
            notice = issue
            return
        }
        review = draft.review()
        if review != nil { notice = "" }
    }

    func editReview() {
        guard !isSending else { return }
        review = nil
    }

    var sendingAvailable: Bool { sendReviewed != nil }

    var canSend: Bool {
        enabled && sendingAvailable && !isSending && composer != nil
            && review?.sendWish != nil && review?.recipient.projectID?.isEmpty == false
    }

    func sendReview() {
        guard canSend, let review, let composer, composer.attachedSheet == nil, let sendReviewed else { return }
        isSending = true
        notice = ""
        Task {
            let outcome = await sendReviewed(review, composer)
            isSending = false
            switch outcome {
            case .sent:
                draft = CaptureDraft(recipient: review.recipient)
                self.review = nil
                notice = "Capture sent."
            case .cancelled:
                break
            case .refused(let reason), .uncertain(let reason):
                notice = reason
            }
        }
    }

    func choosePicture() {
        guard picturesAvailable, enabled, !selecting else { return }
        selecting = true
        dictation.stop()
        notice = ""
        composer?.orderOut(nil)
        float?.orderOut(nil)
        pendingPicture = Task { [weak self] in
            guard let self else { return }
            defer {
                self.selecting = false
                self.pendingPicture = nil
                if self.enabled, let composer = self.composer {
                    self.showFloat()
                    self.show(composer)
                }
            }
            do {
                guard let data = try await self.picturePicker.choose(), !Task.isCancelled else { return }
                guard let image = NSImage(data: data) else { throw CapturePictureError.unreadable }
                let file = try self.library.savePNG(data)
                self.removePicture()
                self.draft.picture = file
                self.picture = image
            } catch {
                self.notice = (error as? CapturePictureError)?.message
                    ?? "The picture could not be captured. You can still write a note."
            }
        }
    }

    func removePicture() {
        if let file = draft.picture {
            do {
                try library.discard(file)
            } catch {
                notice = "The picture could not be deleted."
            }
        }
        draft.picture = nil
        picture = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard notification.object as? NSWindow === composer else { return }
        resetComposer()
        composer = nil
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender !== composer || (!isSending && sender.attachedSheet == nil)
    }

    private func applyEnabled() {
        if enabled {
            showFloat()
            registerShortcut()
        } else {
            shortcut.unregister()
            shortcutUnavailable = false
            float?.orderOut(nil)
            cancelComposer()
        }
    }

    private func registerShortcut() {
        guard enabled else { return }
        shortcutUnavailable = !shortcut.register(key: key, modifiers: modifiers)
    }

    private func showFloat() {
        guard let display = NSScreen.main ?? NSScreen.screens.first else { return }
        if float == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 106, height: 36),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            panel.level = .floating
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            panel.hidesOnDeactivate = false
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.contentView = NSHostingView(rootView: CaptureFloatButton { [weak self] in self?.openComposer() })
            float = panel
        }
        let visible = display.visibleFrame
        float?.setFrameOrigin(NSPoint(x: visible.maxX - 122, y: visible.minY + 20))
        float?.orderFrontRegardless()
    }

    private func openComposer() {
        guard enabled, !selecting else { return }
        if composer == nil {
            let window = makeWindow(title: "Capture", content: CaptureComposerView(model: self))
            window.delegate = self
            composer = window
            loadRoster()
        }
        show(composer)
    }

    private func loadRoster() {
        roster = []
        rosterStatus = "Loading leads…"
        rosterTask = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.readRoster()
                guard !Task.isCancelled else { return }
                self.roster = try CaptureRecipient.roster(from: data)
                self.selectRecipient(CaptureRecipient.preferred(
                    in: self.roster, saved: self.defaults.stringArray(forKey: "capture.recipient")
                ))
                self.rosterStatus = self.roster.isEmpty ? "No local team leads found." : ""
            } catch {
                if !Task.isCancelled { self.rosterStatus = "Local team leads could not be read." }
            }
        }
    }

    private func resetComposer() {
        rosterTask?.cancel()
        pendingPicture?.cancel()
        picturePicker.cancel()
        dictation.cancel()
        removePicture()
        draft = CaptureDraft()
        review = nil
        notice = ""
    }

    private func cleanLibrary() {
        do {
            try library.purgeExpired(keeping: retention)
            libraryProblem = false
            if let file = draft.picture, !FileManager.default.fileExists(atPath: file.path) {
                draft.picture = nil
                picture = nil
                review = nil
                notice = "The local picture expired."
            }
        } catch {
            libraryProblem = true
        }
    }

    private func makeWindow<Content: View>(title: String, content: Content) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.title = title
        window.contentView = NSHostingView(rootView: content)
        window.contentMinSize = NSSize(width: 320, height: 285)
        window.center()
        return window
    }

    private func show(_ window: NSWindow?) {
        NSApplication.shared.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
