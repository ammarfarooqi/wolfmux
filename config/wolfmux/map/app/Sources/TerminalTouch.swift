import AppKit
import CryptoKit

/// What the page may say about a terminal: which agent, to read or to type, and the page's ticket.
/// None of it is shown to the person. The sheet shows what the server answers.
struct TerminalWish: Equatable, Sendable {
    enum Access: String { case read, type }

    let project: String
    let team: String
    let role: String
    let access: Access
    let ticket: String

    var agent: String { "\(project)/\(team)/\(role)" }

    /// nil for anything but exactly these five texts.
    init?(_ words: [String: Any]) {
        guard words.count == 5, let project = words["project"] as? String, let team = words["team"] as? String,
              let role = words["role"] as? String, let access = (words["access"] as? String).flatMap(Access.init(rawValue:)),
              let ticket = words["ticket"] as? String,
              ![project, team, role].contains(where: { $0.isEmpty || $0.count > TerminalWish.longestName }),
              ticket.range(of: "^[A-Za-z0-9_-]{32,64}$", options: .regularExpression) == ticket.startIndex..<ticket.endIndex
        else { return nil }
        self.project = project
        self.team = team
        self.role = role
        self.access = access
        self.ticket = ticket
    }

    private static let longestName = 200
}

struct TerminalProblem: Error {
    let text: String
    let code: String

    init(_ text: String, code: String = "refused") {
        self.text = text
        self.code = code
    }
}

/// The three things the app asks the map server for a touch. The server decides all of them.
protocol TerminalRights: Sendable {
    func question(for wish: TerminalWish) async throws -> TouchQuestion
    func answer(_ id: String, signature: Data) async throws
    /// The right, its terminal and every open question are over.
    func end() async
}

/// Over the app's own mark on the channel, which no request of the page can carry.
struct ServerTerminals: TerminalRights {
    let channel: Channel
    let dataFolder: String

    func question(for wish: TerminalWish) async throws -> TouchQuestion {
        let reply = try await send("/terminal/ask", [
            "project": wish.project, "team": wish.team, "role": wish.role, "access": wish.access.rawValue, "ticket": wish.ticket,
        ])
        guard let question = try TouchQuestion.read(reply, dataFolder: dataFolder) else {
            throw TerminalProblem("Wolfmux answered with something this app cannot read.")
        }
        return question
    }

    func answer(_ id: String, signature: Data) async throws {
        _ = try await send("/terminal/answer", ["id": id, "signature": signature.base64EncodedString()])
    }

    /// Not told when it fails. A server that has ended took every right with it, but one that is only slow can
    /// fail this too: then the right lasts until the page closes the terminal, a later end, or its time is up.
    func end() async { _ = try? await send("/terminal/end", [:]) }

    private struct Refusal: Decodable {
        let error: String
        let text: String
    }

    private func send(_ target: String, _ fields: [String: String]) async throws -> Data {
        let body = try JSONEncoder().encode(fields)
        let reply: Reply = try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { [channel] in
                done.resume(with: Result {
                    try channel.send(method: "POST", target: target, headers: [("Content-Length", String(body.count))],
                                     body: body, asker: .app)
                })
            }
        }
        guard reply.status == 200 else {
            throw (try? JSONDecoder().decode(Refusal.self, from: reply.body)).map { TerminalProblem($0.text, code: $0.error) }
                ?? ChannelError.badReply
        }
        return reply.body
    }
}

/// The one terminal that a question is about, read from the text that gets signed.
struct TerminalQuestion {
    let question: TouchQuestion
    let text: String
    let role: String
    let access: TerminalWish.Access

    private struct Body: Decodable {
        struct Plan: Decodable {
            let kind: String
            let items: [Item]
        }
        struct Item: Decodable {
            let agent: String
            let access: String
        }
        let count: Int
        let text: String
        let list: Plan
    }

    /// Refuses a question for any other agent, or for typing when the person asked to read.
    init(_ question: TouchQuestion, for wish: TerminalWish) throws {
        guard let body = try? JSONDecoder().decode(Body.self, from: Data(question.body.utf8)),
              body.count == 1, body.list.kind == "terminal", body.list.items.count == 1,
              body.list.items[0].agent == wish.agent, body.list.items[0].access == wish.access.rawValue else {
            throw TerminalProblem("Wolfmux asked for another terminal than the one you pressed. Nothing was opened.")
        }
        self.question = question
        text = body.text
        role = wish.role
        access = wish.access
    }

    /// What the system's prompt says after "Wolfmux Map is trying to".
    var reason: String {
        "open the terminal of \(role) \(access == .read ? "to read" : "to read and type"). Code \(question.code)"
    }
}

/// Ends the prompt, the sheet and the right when the person leaves the Mac. The page is not asked.
@MainActor
final class TerminalGuard: NSObject {
    private static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    /// Any program can send the notice of the lock. A false one closes a terminal and opens none.
    static let screenEvents = [screenLocked]
    static let workspaceEvents = [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification]
    static let appEvents = [NSApplication.willTerminateNotification]

    private let sheet: TerminalSheet
    private let rights: TerminalRights

    /// The checks give centers of their own: a notice in the real ones reaches every program on the Mac.
    init(sheet: TerminalSheet, rights: TerminalRights,
         screen: NotificationCenter = DistributedNotificationCenter.default(),
         workspace: NotificationCenter = NSWorkspace.shared.notificationCenter, app: NotificationCenter = .default) {
        self.sheet = sheet
        self.rights = rights
        super.init()
        for name in TerminalGuard.screenEvents {
            if let everywhere = screen as? DistributedNotificationCenter {
                // An app in the background gets these only when it asks for them at once.
                everywhere.addObserver(self, selector: #selector(personLeft(_:)), name: name, object: nil,
                                       suspensionBehavior: .deliverImmediately)
            } else {
                screen.addObserver(self, selector: #selector(personLeft(_:)), name: name, object: nil)
            }
        }
        for (center, names) in [(workspace, TerminalGuard.workspaceEvents), (app, TerminalGuard.appEvents)] {
            for name in names { center.addObserver(self, selector: #selector(personLeft(_:)), name: name, object: nil) }
        }
    }

    @objc nonisolated private func personLeft(_ notification: Notification) {
        Task { @MainActor in
            sheet.interrupt()
            await rights.end()
        }
    }
}
