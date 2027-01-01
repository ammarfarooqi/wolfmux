import CryptoKit
import Foundation

/// In place of the Secure Enclave and the finger. In this check program only.
private struct SoftwareFinger: AnswerSigner {
    let key: P256.Signing.PrivateKey
    /// Signs only once this file is there, so that a test can change something in between.
    let until: String?
    let stop: TouchStop

    func sign(_ message: Data, reason: String) throws -> Data {
        say(["prompt": reason])
        if let until {
            let deadline = Date() + 20
            while !FileManager.default.fileExists(atPath: until), !stop.isStopped, Date() < deadline { usleep(20_000) }
            if stop.isStopped { say(["prompt": "ended"]) }
        }
        return try key.signature(for: message).derRepresentation
    }
}

private func say(_ line: [String: Any]) {
    guard let text = try? JSONSerialization.data(withJSONObject: line, options: .sortedKeys) else { fail("cannot say it") }
    FileHandle.standardOutput.write(text + Data("\n".utf8))
}

private func say(_ outcome: SettingsOutcome) {
    switch outcome {
    case .saved(let now): say(["saved": now.value, "source": now.source.rawValue])
    case .refused(let why): say(["refused": why])
    case .unclear(let what): say(["unclear": what])
    case .needsTouch(let touch):
        say(["from": touch.from, "to": touch.to, "for": touch.forWhom, "loosens": touch.loosens ?? "",
             "command": touch.command ?? "", "code": touch.code ?? "", "sensor": touch.canConfirm,
             "reason": touch.unavailableReason ?? "", "list": touch.list ?? ""])
    }
}

/// One change through the real writer and the teamctl of a throwaway home, with a software key.
///   map-check --settings-touch <home> <key.pem> <project or -> <team or -> <name> <value or --back>
/// CHECK_HOW: cancel | no-sensor | other-ticket | short-wait (2 seconds for a list, not the app's 30). CHECK_UNTIL: the file the made-up finger waits for.
/// CHECK_AGENT and CHECK_MODEL_TIMING select the agent and timing for a model change.
func checkSettingsTouch() -> Never {
    let (home, keyFile, root, team, name, value) = (
        arguments[2], arguments[3], arguments[4], arguments[5], arguments[6], arguments[7])
    let how = ProcessInfo.processInfo.environment["CHECK_HOW"]
    let until = ProcessInfo.processInfo.environment["CHECK_UNTIL"]
    let keyMode = ProcessInfo.processInfo.environment["CHECK_KEY_MODE"]
    let agent = ProcessInfo.processInfo.environment["CHECK_AGENT"]
    let timing = AgentModelChange.Timing(rawValue: ProcessInfo.processInfo.environment["CHECK_MODEL_TIMING"] ?? "next") ?? .next
    guard home != ServerCommand.accountHome else { fail("give a throwaway home, not your own") }
    Task {
        do {
            let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: keyFile, encoding: .utf8))
            guard let teamctl = SettingsTeamctl(command: .installed(home: home)) else { fail("no teamctl") }
            let writer = TouchSettings(
                teamctl: teamctl, source: TeamctlSettings(teamctl: teamctl, longest: how == "short-wait" ? 2 : 30),
                signer: { _, _, stop in SoftwareFinger(key: key, until: until, stop: stop) }, isSensorReady: { how != "no-sensor" })
            let project = root == "-" ? nil : SettingsPlace.Project(root: root, name: "made up")
            let edit: SettingsChange.Value
            if let keyMode {
                if keyMode == "remove" {
                    edit = .backToDefault
                } else {
                    guard let key = makeProviderKey() else {
                        say(.refused(SettingsWords.invalidKey))
                        exit(0)
                    }
                    edit = .key(key, replacing: keyMode == "replace")
                }
            } else if let agent { edit = .model(AgentModelChange(role: agent, model: value, timing: timing)) }
            else { edit = value == "--back" ? .backToDefault : .word(value) }
            let change = SettingsChange(id: name, place: SettingsPlace(project: project, team: team == "-" ? nil : team), value: edit)
            let asked = await writer.write(change, touch: nil) {}
            say(asked)
            guard case .needsTouch(let touch) = asked else { exit(0) }
            if how == "other-ticket" {
                let other = SettingsTouch(ticket: touch.ticket, from: touch.from, to: "something else", forWhom: touch.forWhom,
                                          loosens: touch.loosens, command: touch.command, code: touch.code, hasSensor: true, list: touch.list)
                say(await writer.write(change, touch: other) {})
                exit(0)
            }
            let answering = Task { await writer.write(change, touch: touch) {} }
            if how == "cancel" {
                try await Task.sleep(for: .milliseconds(200))
                answering.cancel()
            }
            say(await answering.value)
            if how == "answer-twice" { say(await writer.write(change, touch: touch) {}) }
            exit(0)
        } catch {
            fail("\(error)")
        }
    }
    dispatchMain()
}

private func makeProviderKey() -> SettingsKey? {
    SettingsKey(typed: String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self))
}
