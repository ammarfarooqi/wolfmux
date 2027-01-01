import CryptoKit
import Foundation
import LocalAuthentication

/// Signs one message. `reason` is the text of the system's prompt.
protocol AnswerSigner {
    func sign(_ message: Data, reason: String) throws -> Data
}

/// Ends the system's prompt of one signature from another thread. Once stopped, no signature comes any more.
final class TouchStop: @unchecked Sendable {
    private let lock = NSLock()
    private var context: LAContext?
    private var stopped = false

    var isStopped: Bool { lock.withLock { stopped } }

    func hold(_ context: LAContext) {
        let isLate = lock.withLock {
            self.context = context
            return stopped
        }
        if isLate { context.invalidate() }
    }

    func stop() {
        let context = lock.withLock {
            stopped = true
            return self.context
        }
        context?.invalidate()
    }
}

/// A key inside the Secure Enclave that works only with a finger on the sensor. The file holds it
/// encrypted for this Mac's Secure Enclave. No password and no Apple Watch can take the finger's
/// place, and adding or removing a finger ends the key: `.biometryCurrentSet`.
struct TouchKey: AnswerSigner {
    let blob: Data
    /// For the checks only: fail instead of raising a prompt.
    var neverAsks = false
    var stop: TouchStop?

    static func name(of publicKey: P256.Signing.PublicKey) -> String {
        let text = Array(Base32.digest(of: publicKey.derRepresentation, length: 16))
        return stride(from: 0, to: 16, by: 4).map { String(text[$0..<$0 + 4]) }.joined(separator: "-")
    }

    /// Whether a finger could be read right now. It asks for nothing.
    static var isReady: Bool {
        SecureEnclave.isAvailable
            && LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
    }

    /// A new key: its name, and its public half from this app's own memory, never read back from a file.
    struct Made: Sendable {
        let name: String
        let publicKey: Data
    }

    /// It asks for no touch, and the key has no power until TouchSetup had it stored. Each key has a file
    /// of its own, so the stored one works until another takes its place.
    static func make(in folder: String) throws -> Made {
        guard isReady else { throw TouchProblem(notReady) }
        guard let access = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage, .biometryCurrentSet], nil
        ) else { throw TouchProblem("macOS refused the rules for the key.") }
        do {
            let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            let name = name(of: key.publicKey)
            try FileManager.default.createDirectory(
                atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try writePrivately(key.dataRepresentation, to: "\(folder)/\(name).blob")
            return Made(name: name, publicKey: key.publicKey.derRepresentation)
        } catch let problem as TouchProblem {
            throw problem
        } catch {
            throw TouchProblem("The key could not be made: \(error.localizedDescription)")
        }
    }

    /// A key that was made and then not stored.
    static func discard(_ name: String, in folder: String) {
        guard isName(name) else { return }
        unlink("\(folder)/\(name).blob")
    }

    private static func isName(_ name: String) -> Bool {
        let letters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567-")
        return name.count == 19 && name.unicodeScalars.allSatisfy(letters.contains)
    }

    /// The key that teamctl named, never another one.
    static func load(_ name: String, from folder: String) throws -> TouchKey {
        guard isName(name),
              let blob = FileManager.default.contents(atPath: "\(folder)/\(name).blob"),
              let key = try? SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob),
              TouchKey.name(of: key.publicKey) == name
        else { throw TouchProblem("The Touch ID key of this app is gone. Set up Touch ID again.") }
        return TouchKey(blob: blob)
    }

    func sign(_ message: Data, reason: String) throws -> Data {
        // A context of its own for each signature: one touch never counts for a second list.
        let context = LAContext()
        context.localizedReason = reason
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        context.interactionNotAllowed = neverAsks
        stop?.hold(context)
        defer { context.invalidate() }
        do {
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: blob, authenticationContext: context)
            return try key.signature(for: message).derRepresentation
        } catch {
            throw TouchProblem(TouchKey.isReady
                ? "No touch was accepted. After a change of your fingerprints, set up Touch ID again."
                : TouchKey.notReady)
        }
    }

    static let notReady = "Touch ID cannot be used right now: no sensor, no finger set up, or the lid is closed."

    private static func writePrivately(_ content: Data, to path: String) throws {
        let part = "\(path).\(UUID().uuidString).part"
        let file = open(part, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard file >= 0 else { throw TouchProblem("The key could not be written to \(path).") }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: content)
            try handle.synchronize()
            try handle.close()
        } catch {
            unlink(part)
            throw error
        }
        guard rename(part, path) == 0 else {
            unlink(part)
            throw TouchProblem("The key could not be written to \(path).")
        }
    }
}
