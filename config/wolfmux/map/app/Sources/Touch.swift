import CryptoKit
import Foundation

/// Why nothing was signed or sent. The text is shown to the person.
struct TouchProblem: Error {
    let text: String
    /// True when teamctl stopped in the middle: some answers may be out.
    var maybeSent = false
    init(_ text: String, maybeSent: Bool = false) {
        self.text = text
        self.maybeSent = maybeSent
    }
}

private final class TouchCommandOutput: @unchecked Sendable {
    // Each pipe has a single writer. The caller reads these after the dispatch group finishes.
    var standard = Data()
    var errors = Data()
}

/// One answer list as `teamctl map touch list` reads it out, with the number its signature is for.
/// The page has no part in it. What is shown is what is signed: both come from `body`.
struct TouchQuestion: Decodable {
    let v: Int
    let id: String
    let data: String
    let number: String
    let ends: Int
    let body: String
    let key: String

    struct Shown: Decodable {
        let count: Int
        let text: String
    }

    /// nil when teamctl says that no list waits.
    static func read(_ output: Data, dataFolder: String) throws -> TouchQuestion? {
        struct Nothing: Decodable { let none: Bool }
        if (try? JSONDecoder().decode(Nothing.self, from: output))?.none == true { return nil }
        guard let question = try? JSONDecoder().decode(TouchQuestion.self, from: output), question.v == 1 else {
            throw TouchProblem("Wolfmux answered with something this app cannot read.")
        }
        // A signature for another data folder would answer other lists than the ones on the map.
        guard question.data == TouchQuestion.realPath(dataFolder) else {
            throw TouchProblem("Wolfmux read the list from another data folder.")
        }
        return question
    }

    func shown() throws -> Shown {
        guard let shown = try? JSONDecoder().decode(Shown.self, from: Data(body.utf8)), shown.count > 0 else {
            throw TouchProblem("Wolfmux answered with something this app cannot read.")
        }
        return shown
    }

    /// The same bytes as touch.message() in touch.py, which checks the signature over them.
    var message: Data {
        let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        return Data("""
            wolfmux map: send this answer list as the human
            v1
            data \(data)
            list \(id)
            digest \(digest)
            number \(number)
            ends \(ends)

            """.utf8)
    }

    /// Stands in the prompt and beside the list.
    var code: String {
        let text = Base32.digest(of: message, length: 6)
        return "\(text.prefix(3))-\(text.suffix(3))"
    }

    func secondsLeft(at now: Date = Date()) -> Double {
        Double(ends) - now.timeIntervalSince1970
    }

    static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

enum Base32 {
    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    static func digest(of content: Data, length: Int) -> String {
        var bits = 0, held = 0, text = ""
        for byte in SHA256.hash(data: content) {
            held = (held << 8 | Int(byte)) & 0xfff
            bits += 8
            while bits >= 5, text.count < length {
                bits -= 5
                text.append(letters[held >> bits & 31])
            }
        }
        return text
    }
}

/// The commands of teamctl that the app runs for a touch. The app carries text and a signature;
/// every decision is teamctl's.
struct TouchCommands {
    let server: ServerCommand
    let teamctl: String
    let dataFolder: String
    /// Exit code of teamctl for "refused, nothing was sent".
    private static let refused: Int32 = 77
    private static let secondsToRead = 60.0

    init?(server: ServerCommand) {
        guard let teamctl = server.teamctl, let dataFolder = server.dataFolder else { return nil }
        self.server = server
        self.teamctl = teamctl
        self.dataFolder = dataFolder
    }

    var keyFolder: String { dataFolder + "/map/touch" }

    /// Only for what the page offers. Whether the key counts is checked by teamctl, at each list and each answer.
    var isEnrolled: Bool { FileManager.default.fileExists(atPath: TouchRootCommand.file(of: getuid())) }

    func question() throws -> TouchQuestion? {
        try TouchQuestion.read(run(["map", "touch", "list"], limit: TouchCommands.secondsToRead), dataFolder: dataFolder)
    }

    /// Sends the list; returns what teamctl says about each answer. It has no time limit: stopping
    /// teamctl in the middle would leave some answers sent and nobody told.
    func answer(_ id: String, signature: Data) throws -> String {
        String(decoding: try run(["map", "touch", "answer", id], given: signature.base64EncodedString() + "\n"), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// What teamctl reads from the one place of the key. nil when none is set up.
    func storedKey() throws -> StoredTouchKey? {
        struct Nothing: Decodable { let none: Bool }
        let said = try run(["map", "touch", "key"], limit: TouchCommands.secondsToRead)
        if (try? JSONDecoder().decode(Nothing.self, from: said))?.none == true { return nil }
        return try TouchCommands.read(said)
    }

    func touchTest() throws -> TouchTest {
        try TouchCommands.read(run(["map", "touch", "test"], limit: TouchCommands.secondsToRead))
    }

    func answerTouchTest(_ signature: Data) throws {
        _ = try run(["map", "touch", "tested"], given: signature.base64EncodedString() + "\n", limit: TouchCommands.secondsToRead)
    }

    private static func read<Value: Decodable>(_ said: Data) throws -> Value {
        guard let value = try? JSONDecoder().decode(Value.self, from: said) else {
            throw TouchProblem("Wolfmux answered with something this app cannot read.")
        }
        return value
    }

    struct DeadlineReached: Error {}

    func run(_ arguments: [String], given: String = "", limit seconds: Double? = nil,
             deadline: DispatchTime? = nil) throws -> Data {
        do { try server.check() } catch {
            throw TouchProblem((error as? ServerCommand.Refusal)?.text ?? "The files of this app could not be checked.")
        }
        if let deadline, DispatchTime.now() >= deadline { throw DeadlineReached() }
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: teamctl)
        process.arguments = arguments
        process.environment = server.environment.merging(["WOLFMUX_DATA": dataFolder]) { _, new in new }
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        let finished = DispatchGroup(), collected = TouchCommandOutput()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        do { try process.run() } catch { throw TouchProblem("teamctl could not be started.") }
        let stop = DispatchWorkItem { process.terminate() }
        if let seconds { DispatchQueue.global().asyncAfter(deadline: .now() + seconds, execute: stop) }
        defer { stop.cancel() }
        // teamctl may end without reading: that must not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? input.fileHandleForWriting.write(contentsOf: Data(given.utf8))
        try? input.fileHandleForWriting.close()
        DispatchQueue.global().async(group: finished) { collected.errors = errors.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: finished) { collected.standard = output.fileHandleForReading.readDataToEndOfFile() }
        if let deadline {
            // A child can keep a pipe open after teamctl exits. The deadline covers the pipes too.
            guard finished.wait(timeout: deadline) == .success else {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                throw DeadlineReached()
            }
        } else {
            finished.wait()
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let why = [collected.standard, collected.errors].map {
                String(decoding: $0.suffix(2000), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            }.filter { !$0.isEmpty }.joined(separator: "\n")
            let isRefused = process.terminationReason == .exit && process.terminationStatus == TouchCommands.refused
            throw TouchProblem(why.isEmpty ? "teamctl stopped without a reason." : why, maybeSent: !isRefused)
        }
        return collected.standard
    }
}
