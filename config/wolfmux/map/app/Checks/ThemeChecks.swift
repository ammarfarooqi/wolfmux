import Foundation

// The Theme handler with made-up file panels and a throwaway defaults suite.
@MainActor
func checkTheme() async -> [String] {
    var failed: [String] = []
    func expect(_ holds: Bool, _ what: String) { if !holds { failed.append(what) } }

    let suite = "wolfmux-theme-check-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    var chosen: URL?
    let theme = MapTheme(defaults: defaults, openFile: { chosen }, saveFile: { chosen })

    var reply = await theme.reply(to: ["do": "load"])
    expect(reply.0 == nil && reply.1 == nil, "nothing is stored at first")
    reply = await theme.reply(to: ["do": "save", "text": "{\"a\":1}"])
    expect(reply.0 as? String == "saved", "save answers saved")
    reply = await theme.reply(to: ["do": "load"])
    expect(reply.0 as? String == "{\"a\":1}", "load returns what was saved")

    let large = String(repeating: "x", count: MapTheme.maxBytes + 1)
    reply = await theme.reply(to: ["do": "save", "text": large])
    expect(reply.0 as? String != "saved", "a large text is not saved")

    reply = await theme.reply(to: ["do": "export", "text": "one"])
    expect(reply.0 as? String != "saved", "a cancelled export writes nothing")
    reply = await theme.reply(to: ["do": "import"])
    expect(reply.0 == nil && reply.1 == nil, "a cancelled import is empty")

    let file = folder.appendingPathComponent("theme.json")
    chosen = file
    reply = await theme.reply(to: ["do": "export", "text": "one"])
    expect(reply.0 as? String == "saved", "export answers saved")
    reply = await theme.reply(to: ["do": "import"])
    expect(reply.0 as? String == "one", "import returns the file")

    try! Data(large.utf8).write(to: file)
    reply = await theme.reply(to: ["do": "import"])
    expect((reply.0 as? String)?.utf8.count == MapTheme.maxBytes + 1, "a large file is cut, so the page refuses it")

    try! Data([0xff, 0xfe, 0xff]).write(to: file)
    reply = await theme.reply(to: ["do": "import"])
    expect(reply.1 != nil, "a file that is not text is an error")

    chosen = folder
    reply = await theme.reply(to: ["do": "import"])
    expect(reply.1 != nil, "a folder is an error")

    let unknown: [Any] = ["load", ["do": "delete"], ["do": "save"], ["do": "export", "text": 1] as [String: Any]]
    for body in unknown {
        reply = await theme.reply(to: body)
        expect(reply.1 != nil, "an unknown message is refused: \(body)")
    }
    return failed
}
