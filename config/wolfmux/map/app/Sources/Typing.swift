import Foundation
import LocalAuthentication

/// Asks who is at the Mac. Throws a `SettingsProblem` unless the answer was yes.
protocol PersonProof: Sendable {
    func ask() async throws
}

/// Touch ID or the Mac password, asked by macOS, each time anew.
struct SystemProof: PersonProof {
    /// macOS writes "Wolfmux Map is trying to" before it. It names all that a yes gives, wherever it is asked from.
    static let reason = "open agent screens and let you type into every agent, until you turn typing off"

    func ask() async throws {
        let context = LAContext()
        context.touchIDAuthenticationAllowableReuseDuration = 0
        defer { context.invalidate() }
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else {
            throw SettingsProblem("It stays off: this Mac has no Touch ID or password to ask for.")
        }
        do {
            guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: SystemProof.reason)
            else { throw LAError(.authenticationFailed) }
        } catch {
            throw SystemProof.problem(for: error)
        }
    }

    static func problem(for error: Error) -> SettingsProblem {
        switch (error as? LAError)?.code {
        case .userCancel, .appCancel, .systemCancel:
            return SettingsProblem("It stays off: you cancelled.", isCancelled: true)
        default:
            return SettingsProblem("It stays off: Touch ID or the password was not accepted.")
        }
    }
}

/// The switch as the map server keeps it, over the app's own mark on the channel.
struct ServerTyping: TypingRight {
    private static let target = "/typing"
    let channel: Channel
    var proof: PersonProof = SystemProof()
    var isScreenOpen: @Sendable () -> Bool = { PersonAtWindow.isScreenOpenNow() }

    func state() async throws -> TypingState { try await send("GET", Data()) }

    func turnOn() async throws -> TypingState {
        try await proof.ask()
        guard isScreenOpen() else { throw SettingsProblem("It stays off: the Mac was locked meanwhile.") }
        return try await send("POST", Data(#"{"on": true}"#.utf8))
    }

    func turnOff() async throws -> TypingState { try await send("POST", Data(#"{"on": false}"#.utf8)) }

    private struct Answer: Decodable {
        let on: Bool
        let since: Double?
        let problem: String?
    }

    private struct Refusal: Decodable { let text: String }

    private func send(_ method: String, _ body: Data) async throws -> TypingState {
        let reply: Reply = try await withCheckedThrowingContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { [channel] in
                done.resume(with: Result {
                    try channel.send(
                        method: method, target: ServerTyping.target,
                        headers: [("Content-Length", String(body.count))], body: body, asker: .app)
                })
            }
        }
        guard reply.status == 200 else {
            throw (try? JSONDecoder().decode(Refusal.self, from: reply.body)).map { SettingsProblem($0.text) }
                ?? ChannelError.badReply
        }
        let answer = try JSONDecoder().decode(Answer.self, from: reply.body)
        return TypingState(since: answer.on ? Date(timeIntervalSince1970: answer.since ?? 0) : nil, problem: answer.problem)
    }
}
