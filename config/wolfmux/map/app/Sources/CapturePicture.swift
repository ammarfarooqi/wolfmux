import AppKit
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

enum CapturePictureError: Error {
    case unavailable, display, singleDisplayRequired, unreadable, oversized

    var message: String {
        switch self {
        case .unavailable: "This Mac could not open the screen picker."
        case .display: "This display could not be matched. Choose another display."
        case .singleDisplayRequired: "Area capture on this version of macOS needs one active display."
        case .unreadable: "The picture could not be read."
        case .oversized: "The picture is over 10 MB. Choose a smaller area."
        }
    }
}

@MainActor
final class CapturePicturePicker: NSObject, SCContentSharingPickerObserver {
    private var choice: CheckedContinuation<SCContentFilter?, Error>?
    private var region: CheckedContinuation<CGRect?, Never>?
    private var overlay: NSPanel?
    private var pickerActive = false

    func choose() async throws -> Data? {
        if #unavailable(macOS 15.2), NSScreen.screens.count > 1 {
            throw CapturePictureError.singleDisplayRequired
        }
        defer { endPicker() }
        guard !Task.isCancelled, let filter = try await chooseDisplay() else { return nil }
        guard !Task.isCancelled else { return nil }
        guard let display = matchingScreen(for: filter) else { throw CapturePictureError.display }
        guard let area = await chooseArea(in: display), !Task.isCancelled else { return nil }
        // Give the window server time to remove the selection UI before the single frame.
        try await Task.sleep(for: .milliseconds(180))
        guard pickerActive else { return nil }
        let config = SCStreamConfiguration()
        config.sourceRect = area
        let scale = CGFloat(filter.pointPixelScale)
        guard scale.isFinite, scale > 0 else { throw CapturePictureError.unreadable }
        config.width = Int(ceil(area.width * scale))
        config.height = Int(ceil(area.height * scale))
        config.showsCursor = false
        config.capturesAudio = false
        let picture = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard pickerActive, !Task.isCancelled else { return nil }
        return try CapturePNG.encode(picture)
    }

    func cancel() {
        resolveChoice(.success(nil))
        resolveRegion(nil)
        endPicker()
    }

    private func chooseDisplay() async throws -> SCContentFilter? {
        try await withCheckedThrowingContinuation { continuation in
            choice = continuation
            let picker = SCContentSharingPicker.shared
            var options = SCContentSharingPickerConfiguration()
            options.allowedPickerModes = [.singleDisplay]
            options.allowsChangingSelectedContent = false
            picker.defaultConfiguration = options
            picker.add(self)
            pickerActive = true
            picker.isActive = true
            picker.present(using: .display)
        }
    }

    private func matchingScreen(for filter: SCContentFilter) -> NSScreen? {
        if #available(macOS 15.2, *) {
            guard filter.includedDisplays.count == 1,
                  let id = filter.includedDisplays.first?.displayID else { return nil }
            return NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id }
        }
        // The picker filter does not expose display IDs before 15.2.
        guard NSScreen.screens.count == 1 else { return nil }
        return NSScreen.screens.first
    }

    private func chooseArea(in screen: NSScreen) async -> CGRect? {
        await withCheckedContinuation { continuation in
            region = continuation
            let panel = CaptureSelectionPanel(
                contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = false
            panel.level = .screenSaver
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            panel.isReleasedWhenClosed = false
            let view = CaptureSelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.selected = { [weak self] area in self?.resolveRegion(area) }
            panel.contentView = view
            overlay = panel
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(view)
        }
    }

    private func resolveChoice(_ result: Result<SCContentFilter?, Error>) {
        guard let choice else { return }
        self.choice = nil
        choice.resume(with: result)
    }

    private func endPicker() {
        guard pickerActive else { return }
        pickerActive = false
        SCContentSharingPicker.shared.remove(self)
        SCContentSharingPicker.shared.isActive = false
    }

    private func resolveRegion(_ area: CGRect?) {
        overlay?.orderOut(nil)
        overlay = nil
        guard let region else { return }
        self.region = nil
        region.resume(returning: area)
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        Task { @MainActor in cancel() }
    }

    nonisolated func contentSharingPicker(
        _ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?
    ) {
        Task { @MainActor in resolveChoice(.success(filter)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in resolveChoice(.failure(CapturePictureError.unavailable)) }
    }
}

private final class CaptureSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class CaptureSelectionView: NSView {
    private var start: CGPoint?
    private var selection = CGRect.zero
    var selected: ((CGRect?) -> Void)?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let end = convert(event.locationInWindow, from: nil)
        let rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                          width: abs(start.x - end.x), height: abs(start.y - end.y))
        selection = rect.integral.intersection(bounds)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        start = nil
        if selection.width >= 4, selection.height >= 4 { selected?(selection) }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            selected?(nil)
        case 36, 76:
            if selection.width >= 4, selection.height >= 4 { selected?(selection) }
        case 123:
            adjust(dx: -12, dy: 0, resize: event.modifierFlags.contains(.shift))
        case 124:
            adjust(dx: 12, dy: 0, resize: event.modifierFlags.contains(.shift))
        case 125:
            adjust(dx: 0, dy: 12, resize: event.modifierFlags.contains(.shift))
        case 126:
            adjust(dx: 0, dy: -12, resize: event.modifierFlags.contains(.shift))
        default:
            super.keyDown(with: event)
        }
    }

    private func adjust(dx: CGFloat, dy: CGFloat, resize: Bool) {
        if selection.isEmpty {
            let width = min(bounds.width, 160)
            let height = min(bounds.height, 100)
            selection = CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                               width: width, height: height)
        }
        if resize {
            selection.size.width = min(bounds.maxX - selection.minX, max(4, selection.width + dx))
            selection.size.height = min(bounds.maxY - selection.minY, max(4, selection.height + dy))
        } else {
            selection.origin.x = min(bounds.maxX - selection.width, max(0, selection.minX + dx))
            selection.origin.y = min(bounds.maxY - selection.height, max(0, selection.minY + dy))
        }
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.38).setFill()
        let dark = NSBezierPath(rect: bounds)
        dark.windingRule = .evenOdd
        if !selection.isEmpty { dark.appendRect(selection) }
        dark.fill()
        NSColor.white.setStroke()
        let border = NSBezierPath(rect: selection)
        border.lineWidth = 2
        border.stroke()
        if selection.isEmpty {
            let hint = NSAttributedString(string: "Drag or use the arrow keys. Shift resizes. Return confirms. Esc cancels.", attributes: [
                .font: NSFont.systemFont(ofSize: 17, weight: .medium), .foregroundColor: NSColor.white,
            ])
            let size = hint.size()
            let text = NSRect(x: (bounds.width - size.width) / 2, y: 44, width: size.width, height: size.height)
            NSColor.black.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: text.insetBy(dx: -16, dy: -9), xRadius: 9, yRadius: 9).fill()
            hint.draw(in: text)
        }
    }
}

enum CapturePNG {
    static func encode(_ image: CGImage) throws -> Data {
        guard let color = CGColorSpace(name: CGColorSpace.sRGB),
              let pixels = CGContext(
                data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                space: color, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { throw CapturePictureError.unreadable }
        pixels.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        let data = NSMutableData()
        guard let raster = pixels.makeImage(),
              let output = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
        else { throw CapturePictureError.unreadable }
        CGImageDestinationAddImage(output, raster, nil)
        guard CGImageDestinationFinalize(output) else { throw CapturePictureError.unreadable }
        guard data.length <= 10_000_000 else { throw CapturePictureError.oversized }
        return data as Data
    }
}
