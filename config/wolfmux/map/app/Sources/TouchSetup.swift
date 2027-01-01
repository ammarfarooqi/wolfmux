import AppKit
import SwiftUI

/// The one command that runs as root, behind the administrator window of macOS: system tools with full
/// paths, no script and no file that this user can write. Only the key and the user's number vary, and
/// both are checked character by character. teamctl reads the file (map/touch.py) and trusts no other place.
enum TouchRootCommand {
    static let folder = "/Library/Application Support/Wolfmux"
    /// An uncompressed P-256 public key in DER form.
    private static let keyLength = 91

    static func file(of user: uid_t) -> String { "\(folder)/touch-\(user).json" }

    /// Writes a new file and then puts it in place in one step. A stop in between leaves the old key.
    static func store(_ key: Data, for user: uid_t) throws -> String {
        let text = key.base64EncodedString(), file = file(of: user), new = "\(file).new"
        guard key.count == keyLength, isKeyText(text), isNumber("\(user)") else {
            throw TouchProblem("This is not a key of this app. Nothing was changed.")
        }
        return [
            "/bin/mkdir -p -m 0755 '\(folder)'",
            "/bin/test ! -L '\(folder)'",
            "/usr/sbin/chown root:wheel '\(folder)'",
            "/bin/chmod -N '\(folder)'",
            "/bin/chmod 0755 '\(folder)'",
            "/bin/rm -f '\(new)'",
            "/usr/bin/printf %s '{\"v\":1,\"key\":\"\(text)\"}' > '\(new)'",
            "/usr/sbin/chown root:wheel '\(new)'",
            "/bin/chmod -N '\(new)'",
            "/bin/chmod 0644 '\(new)'",
            "/bin/mv -fh '\(new)' '\(file)'",
        ].joined(separator: " && ")
    }

    static func remove(for user: uid_t) -> String { "/bin/rm -f '\(file(of: user))'" }

    static func isKeyText(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 43 || $0 == 47 || $0 == 61
        }
    }

    private static func isNumber(_ text: String) -> Bool { !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) } }
}

/// Runs one command as root. macOS asks for the password in its own window; this app never sees it.
protocol AdministratorWindow {
    /// False when the person cancelled: then nothing ran.
    @MainActor func run(_ command: String, prompt: String) throws -> Bool
}

struct MacAdministratorWindow: AdministratorWindow {
    private static let cancelled = -128
    /// With these a program that started the app could add commands to the shell that runs as root.
    private static let shellSettings = ["SHELLOPTS", "BASHOPTS", "PS4", "BASH_ENV", "ENV"]

    static func forgetShellSettings() { shellSettings.forEach { unsetenv($0) } }

    static func script(_ command: String, prompt: String) -> String {
        "do shell script \"\(escaped(command))\" with prompt \"\(escaped(prompt))\" with administrator privileges"
    }

    func run(_ command: String, prompt: String) throws -> Bool {
        MacAdministratorWindow.forgetShellSettings()
        var problem: NSDictionary?
        let script = NSAppleScript(source: MacAdministratorWindow.script(command, prompt: prompt))
        _ = script?.executeAndReturnError(&problem)
        guard script != nil else { throw TouchProblem("macOS did not show the administrator window.") }
        return try MacAdministratorWindow.didRun(problem)
    }

    static func didRun(_ problem: NSDictionary?) throws -> Bool {
        guard let problem else { return true }
        if problem[NSAppleScript.errorNumber] as? Int == MacAdministratorWindow.cancelled { return false }
        throw TouchProblem(problem[NSAppleScript.errorMessage] as? String ?? "macOS did not run the command.")
    }

    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }
}

/// The key that teamctl read from its place.
struct StoredTouchKey: Decodable, Equatable {
    let key: String
    let name: String
    let since: Int

    var date: Date { Date(timeIntervalSince1970: TimeInterval(since)) }
}

/// One test touch: `teamctl map touch test` makes it, and it changes nothing.
struct TouchTest: Decodable {
    let data: String
    let number: String
    let ends: Int
    let key: String

    /// The same bytes as touch.test_message() in touch.py.
    var message: Data {
        Data("wolfmux touch id: a test that changes nothing\nv1\ndata \(data)\nnumber \(number)\nends \(ends)\n".utf8)
    }

    var code: String {
        let text = Base32.digest(of: message, length: 6)
        return "\(text.prefix(3))-\(text.suffix(3))"
    }
}

/// What the setup needs from outside. The checks put their own in place of each.
struct TouchSetupParts {
    var stored: @Sendable () throws -> StoredTouchKey?
    var make: @Sendable () throws -> TouchKey.Made
    var discard: @Sendable (String) -> Void
    /// Whether this app holds the private half. It asks for nothing.
    var holds: @Sendable (String) -> Bool
    var askTest: @Sendable () throws -> TouchTest
    var sign: @Sendable (TouchTest) throws -> Data
    var answerTest: @Sendable (Data) throws -> Void
    var window: AdministratorWindow = MacAdministratorWindow()
    var user = getuid()
    var ask: @MainActor (_ title: String, _ text: String, _ button: String) -> Bool = TouchSetup.alert
}

extension TouchSetupParts {
    init(commands: TouchCommands) {
        let folder = commands.keyFolder
        self.init(
            stored: { try commands.storedKey() },
            make: { try TouchKey.make(in: folder) },
            discard: { TouchKey.discard($0, in: folder) },
            holds: { (try? TouchKey.load($0, from: folder)) != nil },
            askTest: { try commands.touchTest() },
            sign: { try TouchKey.load($0.key, from: folder).sign($0.message, reason: TouchWords.testReason($0.code)) },
            answerTest: { try commands.answerTouchTest($0) })
    }
}

enum TouchWords {
    static let title = "Touch ID"
    static let explanation = """
        One touch can take the place of the word you type in a terminal: for one list of answers, or for one \
        protected setting. Never touch the sensor, and never type your password, for a window you did not just ask for.
        """
    static let password = "macOS asks for your administrator password once, to store this Mac's Touch ID key."
    static let setUp = "Set Up Touch ID…", replace = "Replace Key…", remove = "Remove Key…"
    static let storeTitle = "Store the Touch ID key?", removeTitle = "Remove the Touch ID key?"
    static let removeText = """
        macOS asks for your administrator password once, to remove this Mac's Touch ID key. After that, only the word in \
        your terminal confirms answers. Without a key, Wolfmux may no longer ask you before a protected setting changes.
        """
    static let storePrompt = "Wolfmux Map stores this Mac's Touch ID key."
    static let removePrompt = "Wolfmux Map removes this Mac's Touch ID key."
    static let cancelled = "Cancelled. Nothing was changed."
    static let works = "Touch ID works."
    static let removed = "The key is removed."
    static let testing = "Touch the sensor once to test the new key. The test changes nothing."
    static let otherKey = """
        The stored key is not the one this app made. Do not touch the sensor. Remove the key, then set up Touch ID again.
        """
    static let notHeld = "This app cannot use the stored key. Choose Replace Key to make a new one."
    static let notStored = "The key was not stored."
    static let notRemoved = "The key is still there."
    static let oldKeyStays = "The key you had is still in place."

    static func storeText(_ name: String, inPlaceOf old: String?) -> String {
        let change = old.map { "\nIt comes in place of \($0), which stops working." } ?? ""
        return "\(password)\n\nThe key: \(name)\(change)\n\nThe app never sees your password. After a change of your fingerprints, do this again."
    }
    static func notRead(_ why: String) -> String {
        "The key may be stored, but it could not be read back. \(why) Open Safety again to see which key is there."
    }
    static func testReason(_ code: String) -> String { "test your new Touch ID key. Nothing is changed. Code \(code)" }
    static func testFailed(_ why: String) -> String {
        "The key is stored, but the test touch did not work. \(why) The word in your terminal still works."
    }
}

/// Sets up, replaces and removes the key. It starts only from a click in the Settings window: nothing
/// in the page, in an address or in teamctl leads here.
@MainActor
final class TouchSetup: ObservableObject {
    /// The one of this app, for its Settings window. nil when the app shows made-up agents.
    static var shared: TouchSetup?

    @Published private(set) var stored: StoredTouchKey?
    /// What the last click came to. A later look at the key does not take it away.
    @Published private(set) var status = "" { didSet { if !status.isEmpty { announce(status) } } }
    /// What is wrong with the stored key, as of the last look.
    @Published private(set) var reading = ""
    @Published private(set) var isWorking = false
    private let parts: TouchSetupParts
    private let announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }

    init(parts: TouchSetupParts) { self.parts = parts }

    func refresh() async {
        guard !isWorking else { return }
        do { try await read() } catch {
            stored = nil
            reading = TouchSetup.text(of: error)
        }
    }

    private func read() async throws {
        let found = try await aside(parts.stored)
        stored = found
        reading = found.map { parts.holds($0.name) } == false ? TouchWords.notHeld : ""
    }

    func setUp() async {
        await work { [self] in
            let made = try await aside(parts.make)
            do {
                guard parts.ask(TouchWords.storeTitle, TouchWords.storeText(made.name, inPlaceOf: stored?.name), "Continue"),
                      try parts.window.run(TouchRootCommand.store(made.publicKey, for: parts.user), prompt: TouchWords.storePrompt)
                else {
                    parts.discard(made.name)
                    return TouchWords.cancelled
                }
            } catch { throw await notStored(made, why: TouchSetup.text(of: error)) }
            // What macOS says is not enough: only what teamctl reads back counts.
            do { try await read() } catch { throw TouchProblem(TouchWords.notRead(TouchSetup.text(of: error))) }
            guard let stored else { throw TouchProblem(TouchWords.notStored) }
            guard stored.key == made.publicKey.base64EncodedString(), stored.name == made.name else {
                throw TouchProblem(TouchWords.otherKey)
            }
            status = TouchWords.testing
            do { try await test(made.name) } catch { return TouchWords.testFailed(TouchSetup.text(of: error)) }
            return TouchWords.works
        }
    }

    /// The command failed. Its last step puts the key in place, so look before saying what is there.
    private func notStored(_ made: TouchKey.Made, why: String) async -> TouchProblem {
        do { try await read() } catch { return TouchProblem(TouchWords.notRead(why)) }
        if stored?.name == made.name { return TouchProblem(TouchWords.testFailed(why)) }
        parts.discard(made.name)
        return TouchProblem([TouchWords.notStored, why, stored == nil ? "" : TouchWords.oldKeyStays]
            .filter { !$0.isEmpty }.joined(separator: " "))
    }

    func remove() async {
        await work { [self] in
            guard parts.ask(TouchWords.removeTitle, TouchWords.removeText, "Continue"),
                  try parts.window.run(TouchRootCommand.remove(for: parts.user), prompt: TouchWords.removePrompt)
            else { return TouchWords.cancelled }
            try await read()
            guard stored == nil else { throw TouchProblem(TouchWords.notRemoved) }
            return TouchWords.removed
        }
    }

    private func test(_ name: String) async throws {
        let parts = parts
        try await aside {
            let test = try parts.askTest()
            guard test.key == name else { throw TouchProblem(TouchWords.otherKey) }
            try parts.answerTest(parts.sign(test))
        }
    }

    private func work(_ step: () async throws -> String) async {
        guard !isWorking else { return }
        isWorking = true
        status = ""
        defer { isWorking = false }
        do { status = try await step() } catch {
            // The command may have run before it failed: show what is there now.
            let why = TouchSetup.text(of: error)
            do { try await read() } catch {
                stored = nil
                reading = TouchSetup.text(of: error)
            }
            status = why
        }
    }

    /// teamctl and the sensor block: never on the thread of the windows.
    private func aside<Value: Sendable>(_ step: @escaping @Sendable () throws -> Value) async throws -> Value {
        try await Task.detached(operation: step).value
    }

    private static func text(of error: Error) -> String { (error as? TouchProblem)?.text ?? error.localizedDescription }

    static func alert(_ title: String, _ text: String, _ button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}

/// The part of the Safety section about the key.
struct TouchKeySection: View {
    @ObservedObject var setup: TouchSetup

    var body: some View {
        Section {
            if let stored = setup.stored {
                LabeledContent("Key", value: stored.name).textSelection(.enabled)
                LabeledContent("Set up", value: stored.date.formatted(date: .abbreviated, time: .shortened))
            }
            HStack {
                Button(setup.stored == nil ? TouchWords.setUp : TouchWords.replace) { Task { await setup.setUp() } }
                if setup.stored != nil {
                    Button(TouchWords.remove, role: .destructive) { Task { await setup.remove() } }
                }
                if setup.isWorking { ProgressView().controlSize(.small).accessibilityLabel("Working") }
            }
            .disabled(setup.isWorking)
            if !setup.reading.isEmpty, setup.reading != setup.status {
                Text(verbatim: setup.reading).foregroundStyle(.secondary)
            }
            if !setup.status.isEmpty { Text(verbatim: setup.status).foregroundStyle(.secondary) }
        } header: {
            Text(TouchWords.title)
        } footer: {
            Text(TouchWords.explanation)
        }
        .task { await setup.refresh() }
    }
}
