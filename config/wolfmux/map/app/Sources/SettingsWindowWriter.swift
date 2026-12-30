import Foundation

/// The one way from the window to a setting. Nothing else in the app may change one, apart from the
/// typing switch, which has its own proof (`TypingRight`).
protocol SettingsWriter: Sendable {
    /// Whether this build can change the row at all. If not, the window shows it locked.
    func canChange(_ row: SettingsRow) -> Bool
    /// Whether it can take a value away again.
    func canGoBack(_ row: SettingsRow) -> Bool

    /// `touch` is nil at first. A protected change then comes back as `needsTouch` and has changed nothing.
    /// Once the person has read that question and pressed on, the same change comes again with it: only
    /// then may the writer ask for the finger, once, for this one change. After a cancelled task it
    /// changes nothing, unless the change was already on its way: `sending` says when that begins.
    func write(_ change: SettingsChange, touch: SettingsTouch?, sending: @escaping @MainActor @Sendable () -> Void) async -> SettingsOutcome
}

struct SettingsChange: Sendable {
    enum Value: Sendable {
        case word(String)
        case key(SettingsKey)
        /// For a key: remove it.
        case backToDefault
    }

    let id: String
    /// Only as much as counts for this row: no team for an option of the whole project or Mac.
    let place: SettingsPlace
    let value: Value
}

enum SettingsOutcome: Sendable {
    /// With what Wolfmux says after the change, not with what was asked for.
    case saved(SettingsReadBack)
    /// One sentence for the person. Nothing changed.
    case refused(String)
    case needsTouch(SettingsTouch)
    /// It may have changed. The window says so and reads all values again.
    case unclear(String)
}

struct SettingsReadBack: Equatable, Sendable {
    let value: String
    let source: SettingsRow.Source
}

/// What the finger would allow, in the words the proof covers.
struct SettingsTouch: Equatable, Sendable {
    /// The writer's own mark of this question. The window only hands it back.
    let ticket: String
    let from: String
    let to: String
    let forWhom: String
    /// Nil for an option that is not protected.
    let loosens: String?
    /// The way without the app.
    let command: String?
    /// The system's prompt names the same one.
    var code: String?
    let hasSensor: Bool
    /// The whole signed text, where it is too much for a few lines: a preset, or a very long value. The
    /// finger then counts only after its end was on screen.
    var list: String?
}

/// A key on its way to the Keychain. Printing, logging or inspecting it shows no part of it.
struct SettingsKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let secret: String

    init?(typed: String) {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        secret = trimmed
    }

    var description: String { "(a key)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, children: []) }

    /// For the writer only: hand it on through a pipe, never as an argument.
    func withSecret<Result>(_ use: (String) throws -> Result) rethrows -> Result { try use(secret) }

    func isIn(_ text: String) -> Bool { text.contains(secret) }
}

/// For a build without a teamctl: it changes nothing.
struct LockedSettings: SettingsWriter {
    func canChange(_ row: SettingsRow) -> Bool { false }
    func canGoBack(_ row: SettingsRow) -> Bool { false }

    func write(_ change: SettingsChange, touch: SettingsTouch?, sending: @escaping @MainActor @Sendable () -> Void) async -> SettingsOutcome {
        .refused(SettingsWords.nextVersion)
    }
}
