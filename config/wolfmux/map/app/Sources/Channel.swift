import Darwin
import Foundation

struct Reply {
    let status: Int
    let headers: [String: String]
    let body: Data
}

/// One request while it runs, so that the page can end it.
final class Exchange: @unchecked Sendable {
    private let lock = NSLock()
    private var socket: Int32?
    private var isCancelled = false

    /// Wakes the thread that reads and tells the server that nobody listens any more.
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        isCancelled = true
        if let socket { shutdown(socket, SHUT_RDWR) }
    }

    fileprivate func begin(_ descriptor: Int32) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { throw ChannelError.ended }
        socket = descriptor
    }

    /// Before the socket closes: its number can belong to another one right after.
    fileprivate func finish() {
        lock.lock()
        defer { lock.unlock() }
        socket = nil
    }
}

enum ChannelError: Error {
    case system(String)
    case ended
    case badReply
}

/// The app's private line to the map server it started.
///
/// The server holds one end of a socket pair as its standard input. For every request the
/// app makes a fresh socket pair and sends the server one end of it over that line. There is
/// no port, no socket file and no key that another program could look up. This does not
/// protect against other programs of the same account.
final class Channel: @unchecked Sendable {
    /// Who asks. The server reads it from the byte that brings the request, so that nothing inside
    /// a request of the page can pass for one of the app.
    enum Asker: UInt8 {
        case page = 0x72  // "r"
        case app = 0x6E  // "n"
    }

    static let host = "wolfmux-map.app"
    private static let timeoutSeconds = 20
    private static let maximumReply = 64 * 1024 * 1024

    private let control: Int32
    private let sending = NSLock()
    private let answering = NSLock()
    private var answered = false

    /// Whether the server has ever answered anything.
    var hasAnswered: Bool {
        answering.lock()
        defer { answering.unlock() }
        return answered
    }

    /// Returns the channel and the server's end, which the caller hands over and closes.
    static func open() throws -> (channel: Channel, serverEnd: Int32) {
        let (ours, theirs) = try socketPair()
        return (Channel(control: ours), theirs)
    }

    private init(control: Int32) {
        self.control = control
    }

    deinit {
        close(control)
    }

    /// Sends one request and waits for the whole reply. Blocks, so never call it on the main thread.
    ///
    /// A reply without a length is the output of a terminal and has no planned end. With `onStream`
    /// its parts go there as they come, the first one without a body, and the result has no body.
    func send(
        method: String, target: String, headers: [(String, String)], body: Data,
        asker: Asker = .page, exchange: Exchange = Exchange(), onStream: ((Reply) -> Void)? = nil
    ) throws -> Reply {
        let (ours, theirs) = try Channel.socketPair()
        defer { close(ours) }
        var serverEndIsOpen = true
        // The system can drop a socket that is only in flight, so keep this copy until the
        // server has answered. Above `begin`, which throws when the page has already given up.
        defer { if serverEndIsOpen { close(theirs) } }
        try exchange.begin(ours)
        defer { exchange.finish() }

        try pass(theirs, from: asker)
        let lines = ["\(method) \(target) HTTP/1.0", "Host: \(Channel.host)"]
            + headers.map { "\($0.0): \($0.1)" }
        try Channel.writeAll(ours, Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8) + body)

        var raw = Data()
        var stream: Reply?
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(ours, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count >= 0 else { throw ChannelError.system("read") }
            if serverEndIsOpen {
                close(theirs)
                serverEndIsOpen = false
            }
            if count == 0 { break }
            noteAnswer()
            if let stream, let onStream {
                onStream(Reply(status: stream.status, headers: stream.headers, body: Data(buffer[0..<count])))
                continue
            }
            raw.append(contentsOf: buffer[0..<count])
            if let onStream, let start = try Channel.parseHead(raw), start.headers["Content-Length"] == nil {
                // An agent can be silent for hours. The server ends the reply, or the page does.
                var none = timeval()
                setsockopt(ours, SOL_SOCKET, SO_RCVTIMEO, &none, socklen_t(MemoryLayout<timeval>.size))
                stream = Reply(status: start.status, headers: start.headers, body: Data())
                onStream(Reply(status: start.status, headers: start.headers, body: Data()))
                if !start.body.isEmpty { onStream(start) }
            }
            guard raw.count <= Channel.maximumReply else { throw ChannelError.badReply }
        }
        return try stream ?? Channel.parse(raw)
    }

    private func noteAnswer() {
        answering.lock()
        defer { answering.unlock() }
        answered = true
    }

    static func parse(_ raw: Data) throws -> Reply {
        guard let reply = try parseHead(raw), let length = reply.headers["Content-Length"].flatMap(Int.init),
              length == reply.body.count
        else { throw ChannelError.badReply }  // The server was cut off in the middle.
        return reply
    }

    /// The status, the headers and what is there of the body. Nil while the headers are not complete.
    private static func parseHead(_ raw: Data) throws -> Reply? {
        guard let split = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: raw[raw.startIndex..<split.lowerBound], encoding: .isoLatin1)
        else { throw ChannelError.badReply }
        let lines = head.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0].hasPrefix("HTTP/"), let status = Int(first[1]) else {
            throw ChannelError.badReply
        }
        let headers = Dictionary(lines.dropFirst().compactMap { line -> (String, String)? in
            guard let colon = line.firstIndex(of: ":") else { return nil }
            return (String(line[..<colon]), line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }, uniquingKeysWith: { first, _ in first })
        return Reply(status: status, headers: headers, body: Data(raw[split.upperBound...]))
    }

    /// Sends one byte that carries one descriptor (SCM_RIGHTS). Swift does not import the CMSG
    /// macros; on macOS the header is 12 bytes and both parts are aligned to 4.
    private func pass(_ descriptor: Int32, from asker: Asker) throws {
        sending.lock()
        defer { sending.unlock() }
        let headerSize = MemoryLayout<cmsghdr>.size
        let size = headerSize + MemoryLayout<Int32>.size
        var byte = asker.rawValue
        let storage = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<cmsghdr>.alignment)
        defer { storage.deallocate() }
        storage.storeBytes(
            of: cmsghdr(cmsg_len: socklen_t(size), cmsg_level: SOL_SOCKET, cmsg_type: SCM_RIGHTS), as: cmsghdr.self)
        storage.storeBytes(of: descriptor, toByteOffset: headerSize, as: Int32.self)
        let sent = withUnsafeMutablePointer(to: &byte) { pointer -> Int in
            var vector = iovec(iov_base: pointer, iov_len: 1)
            return withUnsafeMutablePointer(to: &vector) { vectors in
                var message = msghdr()
                message.msg_iov = vectors
                message.msg_iovlen = 1
                message.msg_control = storage
                message.msg_controllen = socklen_t(size)
                while true {
                    let result = sendmsg(control, &message, 0)
                    if result >= 0 || errno != EINTR { return result }
                }
            }
        }
        guard sent == 1 else { throw ChannelError.ended }
    }

    private static func socketPair() throws -> (Int32, Int32) {
        var pair: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw ChannelError.system("socketpair") }
        var on: Int32 = 1
        var limit = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        for descriptor in pair {
            _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
            setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        }
        // Only the app's end: options stay with a socket, and the server sets its own limits.
        for option in [SO_RCVTIMEO, SO_SNDTIMEO] {
            setsockopt(pair[0], SOL_SOCKET, option, &limit, socklen_t(MemoryLayout<timeval>.size))
        }
        return (pair[0], pair[1])
    }

    private static func writeAll(_ descriptor: Int32, _ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw ChannelError.system("write") }
                offset += count
            }
        }
    }
}
