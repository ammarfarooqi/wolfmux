import CryptoKit
import Foundation

/// The one real way to change a setting: `teamctl setting touch ask`, one finger, `teamctl setting touch
/// answer`. The app only carries the question and the signature. teamctl checks both and makes the change.
struct TouchSettings: SettingsWriter {
    /// Exit codes of teamctl after which nothing has changed: refused value, another write, no proof.
    private static let refusals: Set<Int32> = [64, 75, 77]
    private static let longestQuestion: TimeInterval = 60
    private static let longestChange: TimeInterval = 120
    private static let preset = "preset"
    /// More than this is read in a list with an end, not in a line of the sheet.
    private static let longestLine = 200

    let teamctl: SettingsTeamctl
    /// Reads the value back after a change.
    let source: SettingsSource
    /// Made up in the checks, which never ask for a finger.
    var signer: @Sendable (_ name: String, _ folder: String, _ stop: TouchStop) throws -> AnswerSigner = {
        var key = try TouchKey.load($0, from: $1)
        key.stop = $2
        return key
    }
    var isSensorReady: @Sendable () -> Bool = { TouchKey.isReady }

    func canChange(_ row: SettingsRow) -> Bool {
        if row.kind == .key { return row.place == .keychain && row.isProtected && SettingsKeyProvider(rowID: row.id) != nil }
        return [.owner, .team, .project].contains(row.place)
    }

    /// teamctl can take away only what counts for all teams.
    func canGoBack(_ row: SettingsRow) -> Bool { canChange(row) && row.place == .owner }

    func write(_ change: SettingsChange, touch: SettingsTouch?, sending: @escaping @MainActor @Sendable () -> Void) async -> SettingsOutcome {
        do {
            if let touch {
                defer { change.key?.discard() }
                return try await answer(change, touch, sending)
            }
            let asked = try await ask(change)
            if !asked.canConfirm || Task.isCancelled { change.key?.discard() }
            return .needsTouch(asked)
        } catch let problem as SettingsProblem {
            change.key?.discard()
            return .refused(problem.text)
        } catch let problem as TouchProblem {
            change.key?.discard()
            return .refused(problem.text)
        } catch {
            change.key?.discard()
            return .refused(SettingsWords.unreadableAnswer)
        }
    }

    // MARK: The question

    private func ask(_ change: SettingsChange) async throws -> SettingsTouch {
        let team = change.place.team.map { ["--team", $0] } ?? []
        let said = try await teamctl.run(["setting", "touch", "ask"] + words(for: change) + team,
                                         in: change.place.project?.root, limit: Self.longestQuestion)
        guard said.isWhole, said.status == 0 else {
            throw SettingsProblem(change.keyProvider != nil || said.sentence.isEmpty ? SettingsWords.noReason : said.sentence)
        }
        return try shown(String(decoding: said.output, as: UTF8.self), for: change)
    }

    private func words(for change: SettingsChange) throws -> [String] {
        if let provider = change.keyProvider {
            guard change.place == .thisMac else { throw SettingsProblem(SettingsWords.cannotBeSet) }
            switch change.value {
            case .key(let key, let replacing):
                return ["key", replacing ? "replace" : "add", provider.rawValue, try key.prepare(for: provider)]
            case .backToDefault: return ["key", "remove", provider.rawValue]
            default: throw SettingsProblem(SettingsWords.cannotBeSet)
            }
        }
        let value: String
        switch change.value {
        case .word(let word) where change.id == Self.preset: return [Self.preset, word]
        case .model(let edit):
            guard change.id == AgentModel.rowID, change.place.team != nil, AgentModel.knownRole(edit.role),
                  !edit.model.hasPrefix("-"), !edit.model.utf8.contains(0) else { throw SettingsProblem(SettingsWords.cannotBeSet) }
            return ["agent", edit.role, edit.model, edit.timing.rawValue]
        case .key: throw SettingsProblem(SettingsWords.cannotBeSet)
        // teamctl reads such a word as an option, "--unset" even as another change than the one on the screen.
        case .word(let word) where word.hasPrefix("-"): throw SettingsProblem(SettingsWords.cannotBeSet)
        case .word(let word): value = word
        case .backToDefault: value = "--unset"
        }
        return [Self.scope(of: change.place), change.id, value]
    }

    private static func scope(of place: SettingsPlace) -> String {
        place.project == nil ? "owner" : place.team == nil ? "project" : "team"
    }

    /// What the sheet shows, from the very text that will be signed.
    private func shown(_ ticket: String, for change: SettingsChange) throws -> SettingsTouch {
        guard change.key?.isIn(ticket) != true else { throw SettingsProblem(SettingsWords.keyInAnswer) }
        let question = try question(in: ticket)
        guard let body = try? JSONDecoder().decode(SettingsQuestionBody.self, from: Data(question.body.utf8)),
              isAbout(change, body) else { throw SettingsProblem(SettingsWords.unreadableAnswer) }
        let facts = [body.from, body.to, body.for, body.loosens]
        if let key = change.key, (facts + [body.text ?? ""]).contains(where: key.isIn) {
            throw SettingsProblem(SettingsWords.keyInAnswer)
        }
        let isLong = facts.contains { $0.unicodeScalars.count > Self.longestLine }
        // Only the whole text says that the environment of the app wins over the new value.
        let isKeyChange = change.keyProvider != nil
        let keyDeadline = isKeyChange ? Date(timeIntervalSince1970: Double(question.ends)) : nil
        if let keyDeadline {
            guard question.secondsLeft() <= 120, min(keyDeadline, change.key?.expires ?? keyDeadline) > Date() else {
                throw SettingsProblem(SettingsWords.questionTooOld)
            }
        }
        let needsList = isKeyChange || body.op == Self.preset || body.source == "env" || isLong
        guard !needsList || body.text?.isEmpty == false else { throw SettingsProblem(SettingsWords.unreadableAnswer) }
        return SettingsTouch(
            ticket: ticket, from: body.from, to: body.to, forWhom: body.for, loosens: body.loosens,
            command: isKeyChange ? nil : body.command,
            code: question.key.isEmpty ? nil : question.settingsCode, hasSensor: isSensorReady(),
            list: needsList ? body.text : nil, keyDeadline: keyDeadline)
    }

    private func question(in ticket: String) throws -> TouchQuestion {
        guard let question = try TouchQuestion.read(Data(ticket.utf8), dataFolder: teamctl.dataFolder) else {
            throw SettingsProblem(SettingsWords.unreadableAnswer)
        }
        return question
    }

    /// teamctl decides, but a finger is never asked for another change than the one chosen here.
    private func isAbout(_ change: SettingsChange, _ body: SettingsQuestionBody) -> Bool {
        if let provider = change.keyProvider {
            guard change.place == .thisMac, body.root.isEmpty, body.team.isEmpty,
                  body.provider == provider.rawValue, body.service == provider.service else { return false }
            switch change.value {
            case .key(let key, let replacing):
                return body.op == (replacing ? "key-replace" : "key-add") && key.matches(body.commit, for: provider)
            case .backToDefault: return body.op == "key-remove" && body.commit == nil
            default: return false
            }
        }
        guard body.team == change.place.team ?? "", isSameFolder(body.root, change.place.project?.root ?? "") else { return false }
        switch change.value {
        case .key: return false
        case .model(let edit):
            return change.id == AgentModel.rowID && body.op == "agent-model" && body.role == edit.role
                && body.new == edit.model && body.when == edit.timing.rawValue
        case .backToDefault: return body.op == "unset" && body.name == change.id && body.scope == Self.scope(of: change.place)
        case .word(let word) where change.id == Self.preset: return body.op == "preset" && body.name == word
        case .word(let word):
            return body.op == "set" && body.name == change.id && body.scope == Self.scope(of: change.place) && body.new == word
                && (body.to == word || word.isEmpty)
        }
    }

    private func isSameFolder(_ one: String, _ other: String) -> Bool {
        guard !one.isEmpty, !other.isEmpty else { return one == other }
        return URL(fileURLWithPath: one).resolvingSymlinksInPath() == URL(fileURLWithPath: other).resolvingSymlinksInPath()
    }

    // MARK: The answer

    private func answer(_ change: SettingsChange, _ touch: SettingsTouch,
                        _ sending: @MainActor @Sendable () -> Void) async throws -> SettingsOutcome {
        guard change.keyProvider == nil || change.keyAttempt.begin() else { throw SettingsProblem(SettingsWords.questionTooOld) }
        guard try shown(touch.ticket, for: change) == touch, touch.canConfirm else {
            throw SettingsProblem(SettingsWords.unreadableAnswer)
        }
        let question = try question(in: touch.ticket)
        guard question.secondsLeft() > 0 else { throw SettingsProblem(SettingsWords.questionTooOld) }
        guard !Task.isCancelled else { throw SettingsProblem(SettingsWords.stopped) }
        let signature: Data
        do { signature = try await sign(question, before: change.key?.expires) } catch {
            throw Task.isCancelled ? SettingsProblem(SettingsWords.stopped) : error
        }
        guard !Task.isCancelled else { throw SettingsProblem(SettingsWords.stopped) }
        guard question.secondsLeft() > 0 else { throw SettingsProblem(SettingsWords.questionTooOld) }
        let signatureLine = signature.base64EncodedString() + "\n"
        let input: SettingsTeamctl.Input
        if let key = change.key, let deadline = touch.keyDeadline {
            input = .key(signature: signatureLine, key, deadline: deadline)
        } else {
            input = .signature(signatureLine)
        }
        // From here on nothing stops it: what teamctl says is what happened.
        await sending()
        let said: SettingsTeamctl.Said
        do {
            said = try await teamctl.run(["setting", "touch", "answer", question.id], in: change.place.project?.root,
                                         given: input, limit: Self.longestChange, leavesIt: true,
                                         reportOutput: change.keyProvider == nil)
        } catch {
            return .unclear(SettingsWords.maybeChanged)
        }
        guard said.isWhole, said.status == 0 else {
            if said.isWhole, Self.refusals.contains(said.status) {
                if change.keyProvider != nil { return .refused(SettingsWords.cannotBeSet) }
                if !said.sentence.isEmpty { return .refused(said.sentence) }
            }
            return .unclear(said.sentence.isEmpty ? SettingsWords.maybeChanged : said.sentence)
        }
        return await readBack(change)
    }

    /// It waits for the finger, so not on the main thread. A cancelled task ends the system's prompt.
    private func sign(_ question: TouchQuestion, before keyExpiry: Date?) async throws -> Data {
        let stop = TouchStop()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(with: Result {
                        guard !stop.isStopped else { throw SettingsProblem(SettingsWords.stopped) }
                        guard question.secondsLeft() > 0, keyExpiry.map({ $0 > Date() }) != false else {
                            throw SettingsProblem(SettingsWords.questionTooOld)
                        }
                        return try signer(question.key, teamctl.dataFolder + "/map/touch", stop)
                            .sign(question.settingsMessage, reason: SettingsWords.touchReason(question.settingsCode))
                    })
                }
            }
        } onCancel: { stop.stop() }
    }

    private func readBack(_ change: SettingsChange) async -> SettingsOutcome {
        guard let row = try? await source.list(for: change.place).rows.first(where: { $0.id == change.id }),
              let value = row.value else { return .unclear(SettingsWords.changedUnread) }
        if change.keyProvider != nil {
            let expected = change.key == nil ? SettingsRow.keyWords.none : SettingsRow.keyWords.stored
            guard value == expected else { return .unclear(SettingsWords.keyStateUnknown) }
        }
        return .saved(SettingsReadBack(value: value, source: row.source))
    }
}

/// The fields of the signed text that the window needs. teamctl checks all of them again.
private struct SettingsQuestionBody: Decodable {
    let op: String, from: String, to: String, `for`: String, loosens: String, command: String
    let root: String, team: String
    let name: String?
    /// The whole question, line by line.
    let text: String?
    /// Not there for a preset.
    let scope: String?
    let source: String?
    let new: String?
    let role: String?
    let when: String?
    let provider: String?
    let service: String?
    let commit: String?
}

extension TouchQuestion {
    /// The same bytes as `settings_message()` in touch.py, which checks the signature over them. The first
    /// line keeps it apart from a signature for an answer list.
    var settingsMessage: Data {
        let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        return Data([
            "wolfmux settings: change this one setting as the human", "v1", "data \(data)", "change \(id)", "digest \(digest)",
            "number \(number)", "ends \(ends)", ""
        ].joined(separator: "\n").utf8)
    }

    /// Stands in the prompt and on the sheet, so that a person can see that they belong together.
    var settingsCode: String {
        let text = Base32.digest(of: settingsMessage, length: 6)
        return "\(text.prefix(3))-\(text.suffix(3))"
    }
}
