import AppKit
import CryptoKit

/// In place of the Secure Enclave and the finger. In this check program only.
private struct SoftwareSigner: AnswerSigner {
    let key: P256.Signing.PrivateKey
    func sign(_ message: Data, reason: String) throws -> Data {
        print("prompt \(reason)")
        return try key.signature(for: message).derRepresentation
    }
}

private func touchCommands(home: String) -> TouchCommands {
    guard home != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
    guard let commands = TouchCommands(server: .installed(home: home)) else { fail("no teamctl") }
    return commands
}

@MainActor private func settle(_ sheet: TouchSheet) async throws {
    for _ in 0..<600 {
        try await Task.sleep(nanoseconds: 50_000_000)
        if sheet.canConfirm || sheet.state == .ended || (sheet.state == .waiting && !sheet.sawTheEnd) { return }
    }
    fail("the sheet still works: \(sheet.status)")
}

/// The sheet with a teamctl and a list of the test, up to what it says after the touch.
func checkTouch(home: String, keyFile: String, picture: String) -> Never {
    Task { @MainActor in
        do {
            let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: keyFile, encoding: .utf8))
            let sheet = TouchSheet(commands: touchCommands(home: home)) { _ in SoftwareSigner(key: key) }
            sheet.open(over: nil, quietly: false)
            try await settle(sheet)
            while sheet.state == .waiting {
                print("code \(sheet.shownCode)")
                print("text \(sheet.shownText.debugDescription)")
                if let view = sheet.window.contentView {
                    view.layoutSubtreeIfNeeded()
                    guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { fail("no picture") }
                    // The window draws its background itself, so a picture of the view alone has none.
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
                    view.effectiveAppearance.performAsCurrentDrawingAppearance {
                        NSColor.windowBackgroundColor.setFill()
                        view.bounds.fill()
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    view.cacheDisplay(in: view.bounds, to: image)
                    try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: picture))
                }
                // What the page can cause while a list is on screen: nothing.
                sheet.open(over: nil, quietly: true)
                sheet.openFromPage(over: nil, isPressed: true)
                guard sheet.state == .waiting else { fail("the page changed a list on screen") }
                if !sheet.sawTheEnd {
                    try await Task.sleep(nanoseconds: 2_500_000_000)
                    sheet.confirm(nil)
                    guard !sheet.canConfirm, sheet.state == .waiting else { fail("confirmed without its end on screen") }
                    print("held until the end is seen")
                    sheet.scrollToEnd()
                }
                guard sheet.canConfirm else { fail("the page changed a list on screen") }
                sheet.confirm(nil)
                try await settle(sheet)
                print("says \(sheet.status.debugDescription)")
            }
            print("end \(sheet.status.debugDescription)")
            let last = sheet.status
            sheet.open(over: nil, quietly: true)
            sheet.openFromPage(over: nil, isPressed: true)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            guard sheet.status == last, sheet.state == .ended else { fail("the page cleared: \(last)") }
            print("after a page look: still there")
            exit(0)
        } catch { fail("\(error)") }
    }
    NSApplication.shared.run()
    exit(1)
}

func checkTouchKey(home: String) -> Never {
    let folder = touchCommands(home: home).keyFolder
    guard TouchKey.isReady else {
        print("not ready")
        exit(0)
    }
    do {
        let made = try TouchKey.make(in: folder), name = made.name
        print("name \(name)\npublic \(made.publicKey.base64EncodedString())")
        var key = try TouchKey.load(name, from: folder)
        key.neverAsks = true
        do {
            _ = try key.sign(Data("x".utf8), reason: "never shown")
            fail("signed without a touch")
        } catch let problem as TouchProblem {
            print("refused \(problem.text)")
        }
        exit(0)
    } catch { fail((error as? TouchProblem)?.text ?? "\(error)") }
}
