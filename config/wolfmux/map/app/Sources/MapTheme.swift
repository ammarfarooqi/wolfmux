import AppKit
import UniformTypeIdentifiers
import WebKit

/// Keeps the page's theme choice, and reads or writes a theme file the person picks in a file panel.
/// The page never names a path. What a file says is checked by the page; here it is only text.
@MainActor
final class MapTheme: NSObject, WKScriptMessageHandlerWithReply {
    static let name = "mapTheme"
    static let maxBytes = 64 * 1024  // MAX_FILE_BYTES in web/themes/custom.mjs.
    private static let key = "mapTheme"
    private static let refused = "refused"

    private let defaults: UserDefaults
    private let openFile: () async -> URL?
    private let saveFile: () async -> URL?

    init(defaults: UserDefaults = .standard,
         openFile: @escaping () async -> URL? = MapTheme.askWhichFile,
         saveFile: @escaping () async -> URL? = MapTheme.askWhereToSave) {
        self.defaults = defaults
        self.openFile = openFile
        self.saveFile = saveFile
    }

    func userContentController(
        _ controller: WKUserContentController, didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard message.name == MapTheme.name, OwnPage.sent(message) else { return (nil, MapTheme.refused) }
        return await reply(to: message.body)
    }

    func reply(to body: Any) async -> (Any?, String?) {
        guard let body = body as? [String: Any], let action = body["do"] as? String else {
            return (nil, MapTheme.refused)
        }
        let text = (body["text"] as? String).flatMap { $0.utf8.count <= MapTheme.maxBytes ? $0 : nil }
        switch action {
        case "load":
            return (defaults.string(forKey: MapTheme.key), nil)
        case "save":
            guard let text else { return (nil, MapTheme.refused) }
            defaults.set(text, forKey: MapTheme.key)
            return ("saved", nil)
        case "export":
            guard let text else { return (nil, MapTheme.refused) }
            guard let url = await saveFile() else { return (nil, nil) }
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch { return (nil, MapTheme.refused) }
            return ("saved", nil)
        case "import":
            guard let url = await openFile() else { return (nil, nil) }
            return read(url)
        default:
            return (nil, MapTheme.refused)
        }
    }

    /// At most one byte more than a theme may have is read, so the page can say it is too large.
    private func read(_ url: URL) -> (Any?, String?) {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else { return (nil, MapTheme.refused) }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: MapTheme.maxBytes + 1) else { return ("", nil) }
        if data.count > MapTheme.maxBytes { return (String(repeating: " ", count: data.count), nil) }
        guard let text = String(data: data, encoding: .utf8) else { return (nil, MapTheme.refused) }
        return (text, nil)
    }

    private static func askWhichFile() async -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return await panel.begin() == .OK ? panel.url : nil
    }

    private static func askWhereToSave() async -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "wolfmux-theme.json"
        return await panel.begin() == .OK ? panel.url : nil
    }
}
