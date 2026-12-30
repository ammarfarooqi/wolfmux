import AppKit
import SwiftUI

/// The changes one touch would make, as signed. It says once that their end was on screen: a change below
/// the edge must not be allowed by somebody who never saw that it is there.
struct SettingsChangeList: NSViewRepresentable {
    let text: String
    let onEnd: @MainActor () -> Void

    func makeNSView(context: Context) -> SettingsChangeScroll { SettingsChangeScroll(text: text, onEnd: onEnd) }
    func updateNSView(_ view: SettingsChangeScroll, context: Context) {}
}

final class SettingsChangeScroll: NSScrollView {
    private let list = NSTextView()
    private let onEnd: @MainActor () -> Void
    private var sawTheEnd = false

    init(text: String, onEnd: @escaping @MainActor () -> Void) {
        self.onEnd = onEnd
        super.init(frame: .zero)
        list.isEditable = false
        list.isRichText = false
        list.font = SettingsLayout.listFont
        list.textContainerInset = SettingsLayout.listInset
        list.isVerticallyResizable = true
        list.autoresizingMask = [.width]
        list.string = text.components(separatedBy: "\n").map(\.visible).joined(separator: "\n")
        // The text leaves the cursor at its end, and Page Down would jump there.
        list.setSelectedRange(NSRange(location: 0, length: 0))
        list.setAccessibilityLabel(SettingsWords.changes)
        list.setAccessibilityCustomActions([NSAccessibilityCustomAction(name: SettingsWords.toTheEnd) { [weak list] in
            list?.scrollToEndOfDocument(nil)
            return list != nil
        }])
        documentView = list
        hasVerticalScroller = true
        borderType = .lineBorder
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(looked), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a file") }

    /// The keyboard starts here, so that Page Down and End work at once.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.list)
            self.lookForTheEnd()
        }
    }

    override func layout() {
        super.layout()
        lookForTheEnd()
    }

    @objc private func looked(_ notification: Notification) { lookForTheEnd() }

    private func lookForTheEnd() {
        guard !sawTheEnd, window != nil, contentView.bounds.height > 1, let container = list.textContainer else { return }
        list.layoutManager?.ensureLayout(for: container)
        // Before the first layout the list has no height yet, and its end would seem to be seen.
        let height = list.layoutManager?.usedRect(for: container).maxY ?? .infinity
        guard height > 1, list.frame.height >= height else { return }
        guard contentView.documentVisibleRect.maxY >= list.frame.maxY - 1 else { return }
        sawTheEnd = true
        // Not in the middle of a layout: it changes what SwiftUI shows.
        DispatchQueue.main.async { [onEnd] in onEnd() }
    }
}
