import CryptoKit
import Foundation
import Security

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
        case model(AgentModelChange)
        case key(SettingsKey, replacing: Bool)
        /// For a key: remove it.
        case backToDefault
    }

    let id: String
    /// Only as much as counts for this row: no team for an option of the whole project or Mac.
    let place: SettingsPlace
    let value: Value
    let keyAttempt = KeyAttempt()

    var key: SettingsKey? {
        if case .key(let key, _) = value { return key }
        return nil
    }

    var keyProvider: SettingsKeyProvider? { SettingsKeyProvider(rowID: id) }

    /// One attempt even for removal, which has no key bytes to consume.
    final class KeyAttempt: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false

        func begin() -> Bool {
            lock.withLock {
                guard !used else { return false }
                used = true
                return true
            }
        }
    }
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
    var canConfirm: Bool { hasSensor && code != nil }
    var unavailableReason: String? {
        if !hasSensor { return command == nil ? SettingsWords.sensorUnavailable : SettingsWords.noSensor }
        return code == nil ? SettingsWords.touchNotSetUp : nil
    }
    /// The whole signed text, where it is too much for a few lines: a preset, or a very long value. The
    /// finger then counts only after its end was on screen.
    var list: String?
    var keyDeadline: Date? = nil
}

/// The editable provider rows and the Keychain services named by lib/providers.sh.
enum SettingsKeyProvider: String, CaseIterable, Sendable {
    case glm, kimi, moonshot, deepseek, byteplus, minimax, qwen, openrouter

    private var rowID: String { rawValue + "-key-change" }
    var service: String { self == .glm ? "zai-coding-plan" : "wolfmux-" + rawValue }

    init?(rowID: String) {
        guard let provider = Self.allCases.first(where: { $0.rowID == rowID }) else { return nil }
        self = provider
    }
}

/// A single pending save. The sheet can hold the same object while the writer uses it off the main thread.
final class SettingsKey: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private struct Proof {
        let provider: SettingsKeyProvider
        let random: String
        let commit: String
    }

    let expires = Date() + 120
    private let lock = NSLock()
    private var secret: String?
    private var proof: Proof?

    init?(typed: String) {
        let trimmed = typed.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        let bytes = trimmed.utf8
        guard (8...512).contains(bytes.count),
              let first = bytes.first, Self.isWordStart(first),
              bytes.allSatisfy({ Self.isWordStart($0) || ".~+/=:-".utf8.contains($0) }) else { return nil }
        secret = trimmed
    }

    private static func isWordStart(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 95, 97...122: true
        default: false
        }
    }

    var description: String { "(key)" }
    var debugDescription: String { description }
    var customMirror: Mirror { Mirror(self, unlabeledChildren: [description]) }

    /// Generate fresh material for exactly one ask. The hash framing matches key_commit in touch.py.
    func prepare(for provider: SettingsKeyProvider) throws -> String {
        try lock.withLock {
            guard let secret, proof == nil, Date() < expires else {
                throw SettingsProblem(SettingsWords.questionTooOld)
            }
            var bytes = [UInt8](repeating: 0, count: 32)
            let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            guard status == errSecSuccess else { throw SettingsProblem(SettingsWords.cannotBeSet) }
            let random = bytes.map { String(format: "%02x", $0) }.joined()
            var hash = SHA256()
            for part in ["wolfmux settings: this key of this provider", provider.rawValue, random, secret] {
                hash.update(data: Data("\(part.utf8.count):".utf8))
                hash.update(data: Data(part.utf8))
            }
            let commit = hash.finalize().map { String(format: "%02x", $0) }.joined()
            proof = Proof(provider: provider, random: random, commit: commit)
            return commit
        }
    }

    func matches(_ commit: String?, for provider: SettingsKeyProvider) -> Bool {
        lock.withLock {
            guard let proof else { return false }
            return proof.provider == provider && proof.commit == commit
        }
    }

    func isIn(_ text: String) -> Bool {
        lock.withLock {
            secret.map { text.contains($0) } == true || proof.map { text.contains($0.random) } == true
        }
    }

    /// Called when opening the stdin pipe. The payload has no other destination.
    func takeInput(signature: String, before deadline: Date) throws -> Data {
        try lock.withLock {
            defer { (secret, proof) = (nil, nil) }
            guard let secret, let proof, Date() < min(expires, deadline) else {
                throw SettingsProblem(SettingsWords.questionTooOld)
            }
            var payload = Data(signature.utf8)
            payload.append(contentsOf: proof.random.utf8)
            payload.append(10)
            payload.append(contentsOf: secret.utf8)
            payload.append(10)
            return payload
        }
    }

    func discard() { lock.withLock { (secret, proof) = (nil, nil) } }
}

/// For a build without a teamctl: it changes nothing.
struct LockedSettings: SettingsWriter {
    func canChange(_ row: SettingsRow) -> Bool { false }
    func canGoBack(_ row: SettingsRow) -> Bool { false }

    func write(_ change: SettingsChange, touch: SettingsTouch?, sending: @escaping @MainActor @Sendable () -> Void) async -> SettingsOutcome {
        .refused(SettingsWords.nextVersion)
    }
}
