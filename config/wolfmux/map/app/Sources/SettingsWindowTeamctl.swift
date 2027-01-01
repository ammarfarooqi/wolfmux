import Foundation

/// Runs the teamctl of this build for the settings window: the same one, with the same short environment,
/// as the map server. Nothing goes through a shell, and nothing typed goes into an argument by itself.
struct SettingsTeamctl: Sendable {
    struct Said {
        let status: Int32
        let isWhole: Bool
        let output: Data
        /// What teamctl tells the person, without its own name before it.
        let sentence: String
    }

    enum Input: Sendable {
        case signature(String)
        case key(signature: String, SettingsKey, deadline: Date)

        func take() throws -> Data {
            switch self {
            case .signature(let signature): Data(signature.utf8)
            case .key(let signature, let key, let deadline): try key.takeInput(signature: signature, before: deadline)
            }
        }
    }

    private static let mostBytes = 4 << 20
    private static let mostSentence = 1000

    let dataFolder: String
    private let teamctl: String
    private let command: ServerCommand

    /// Nil for a server without a teamctl: the made-up one of the checks.
    init?(command: ServerCommand) {
        guard let teamctl = command.teamctl, let dataFolder = command.dataFolder else { return nil }
        (self.teamctl, self.dataFolder, self.command) = (teamctl, dataFolder, command)
    }

    /// With `leavesIt` a call that takes too long is left alone to finish: a change must not be stopped half
    /// way. teamctl takes the project from its working folder.
    func run(_ arguments: [String], in folder: String?, given: Input? = nil, limit: TimeInterval, leavesIt: Bool = false, reportOutput: Bool = true) async throws -> Said {
        try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                done.resume(with: Result { try wait(for: arguments, in: folder, given: given, limit: limit, leavesIt: leavesIt, reportOutput: reportOutput) })
            }
        }
    }

    private func wait(for arguments: [String], in folder: String?, given: Input?, limit: TimeInterval, leavesIt: Bool, reportOutput: Bool) throws -> Said {
        do { try command.check() } catch {
            throw SettingsProblem((error as? ServerCommand.Refusal)?.text ?? SettingsWords.noTeamctl)
        }
        let process = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        process.executableURL = URL(fileURLWithPath: teamctl)
        process.arguments = arguments
        process.environment = command.environment.merging(["WOLFMUX_DATA": dataFolder]) { _, new in new }
        process.currentDirectoryURL = URL(fileURLWithPath: folder ?? command.environment["HOME"] ?? "/")
        (process.standardInput, process.standardOutput, process.standardError) = (input, output, errors)
        try Self.start(process, input: input, given: given)
        let deadline = Date() + limit
        var said: Data?
        let reading = DispatchGroup()
        DispatchQueue.global(qos: .userInitiated).async(group: reading) {
            said = Self.readAll(of: errors.fileHandleForReading, until: deadline)
        }
        let answer = Self.readAll(of: output.fileHandleForReading, until: deadline)
        reading.wait()
        guard let answer, let said else {
            if leavesIt {
                // Its pipes stay open until it ends, or its next word would end it.
                process.terminationHandler = { _ in withExtendedLifetime((output, errors)) {} }
            } else {
                process.terminate()
            }
            throw SettingsProblem(SettingsWords.listTooSlow)
        }
        process.waitUntilExit()
        return Said(status: process.terminationStatus, isWhole: process.terminationReason == .exit,
                    output: reportOutput ? answer : Data(), sentence: reportOutput ? Self.sentence(in: said) : "")
    }

    private static func start(_ process: Process, input: Pipe, given: Input?) throws {
        let payload = try given?.take()
        do { try process.run() } catch { throw SettingsProblem(SettingsWords.noTeamctl) }
        // teamctl may end without reading: that must not end the app.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        if let payload { try? input.fileHandleForWriting.write(contentsOf: payload) }
        try? input.fileHandleForWriting.close()
    }

    private static func sentence(in said: Data) -> String {
        String(decoding: said.suffix(mostSentence), as: UTF8.self)
            .replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            .split(whereSeparator: \.isNewline)
            .map { $0.hasPrefix("teamctl: ") ? String($0.dropFirst("teamctl: ".count)) : String($0) }
            .joined(separator: " ")
    }

    /// Nil when it takes too long or is far too much.
    private static func readAll(of handle: FileHandle, until deadline: Date) -> Data? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while data.count <= mostBytes {
            var waiting = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
            let left = deadline.timeIntervalSinceNow
            if left <= 0 { return nil }
            let ready = poll(&waiting, 1, Int32(left * 1000) + 1)
            if ready < 0, errno == EINTR { continue }
            guard ready > 0 else { return nil }
            let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count >= 0 else { return nil }
            if count == 0 { return data }
            data.append(contentsOf: buffer[0..<count])
        }
        return nil
    }
}
