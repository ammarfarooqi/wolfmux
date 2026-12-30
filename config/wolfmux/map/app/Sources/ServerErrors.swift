import Foundation

/// The last lines the server wrote to its standard error. They are kept in memory and written to
/// one small private file only when the server stops, so that a failure has a cause to look at.
final class ServerErrors {
    static let fileName = "server-errors.log"
    private static let limit = 8192

    let pipe = Pipe()
    private let folder: String
    private let queue = DispatchQueue(label: "wolfmux.map.server-errors")
    private let source: DispatchSourceRead
    private let input: Int32
    private var tail = Data()

    init(folder: String) {
        self.folder = folder
        input = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(input, F_SETFL, fcntl(input, F_GETFL) | O_NONBLOCK)
        source = DispatchSource.makeReadSource(fileDescriptor: input, queue: queue)
        source.setEventHandler { [weak self] in self?.read() }
        source.resume()
    }

    deinit { source.cancel() }

    /// Takes what is there and never waits: a program the server started can hold the other end.
    private func read() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = Darwin.read(input, &buffer, buffer.count)
            if count == 0 { source.cancel() }
            guard count > 0 else { return }
            tail.append(contentsOf: buffer[0..<count])
            tail = Data(tail.suffix(ServerErrors.limit))
        }
    }

    /// Replaces the file of last time. The path to show, or nil if nothing was written.
    func save(ended: String) -> String? {
        let said: Data = queue.sync {
            read()
            return tail
        }
        let time = ISO8601DateFormatter().string(from: Date())
        let text = Data("\(time) the map server ended, \(ended)\n".utf8) + said
        // The server makes this folder, but it may have failed before that.
        mkdir(folder, 0o700)
        let directory = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        defer { close(directory) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o777 == 0o700 else { return nil }
        // Always a new file: never through a link, never with the rights of an older one.
        unlinkat(directory, ServerErrors.fileName, 0)
        let file = openat(directory, ServerErrors.fileName, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        defer { close(file) }
        guard text.withUnsafeBytes({ write(file, $0.baseAddress, $0.count) }) == text.count else { return nil }
        return folder + "/" + ServerErrors.fileName
    }
}
