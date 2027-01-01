import Foundation

// What the settings window reads: the JSON of `teamctl setting list --json` and `teamctl setting teams --json`.
// It holds words of the owner and of teams, so every text goes through `plain` on its way to the window.

/// For whom the window shows values: one team, all teams of one project, or only this Mac.
struct SettingsPlace: Hashable, Sendable {
    struct Project: Hashable, Sendable {
        let root: String
        let name: String
    }

    var project: Project?
    var team: String?

    static let thisMac = SettingsPlace()
}

/// One option. Values are strings; which control fits is `control`.
struct SettingsRow: Decodable, Identifiable, Equatable, Sendable {
    enum Place: String, Decodable, Sendable { case owner, team, project, keychain, login, app, none }
    enum Kind: String, Decodable, Sendable { case bool, choice, int, text, key, info }
    enum Source: String, Decodable, Sendable { case own, project, `default`, unset }

    enum Control: Equatable {
        case onOff(isOn: Bool)
        case choice([String])
        case number
        case text
        case agentModels([AgentModel])
        case logins(GitHubLogins)
        case key(isStored: Bool)
        case shown
    }

    static let keyWords = (stored: "stored", none: "none")

    let id: String
    let section: SettingsSection
    let name: String
    let help: String
    let place: Place
    /// Whether the change can loosen a rule, cost money or delete something.
    let isProtected: Bool
    let isAdvanced: Bool
    let isShownOnly: Bool
    let kind: Kind
    let choices: [String]
    let min: Int?
    let max: Int?
    private(set) var value: String?
    private(set) var source: Source
    let defaultValue: String?
    let takesEffect: String?
    let command: String?
    private(set) var error: String?

    private enum Key: String, CodingKey {
        case id, section, name, help, `where`, proof, advanced, shown_only, kind, choices, min, max
        case value, source, `default`, takes_effect, command, error
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: Key.self)
        id = try box.decode(String.self, forKey: .id)
        let isGitHub = GitHubSettings.ids.contains(id)
        section = try isGitHub ? .github : box.decode(SettingsSection.self, forKey: .section)
        name = try box.decode(String.self, forKey: .name)
        help = try box.decode(String.self, forKey: .help)
        place = try box.decode(Place.self, forKey: .where)
        isProtected = try box.decode(Bool.self, forKey: .proof)
        isAdvanced = try box.decode(Bool.self, forKey: .advanced) && !isGitHub  // Its section has all of it.
        isShownOnly = try box.decode(Bool.self, forKey: .shown_only)
        kind = try box.decode(Kind.self, forKey: .kind)
        choices = try box.decodeIfPresent([String].self, forKey: .choices) ?? []
        min = try box.decodeIfPresent(Int.self, forKey: .min)
        max = try box.decodeIfPresent(Int.self, forKey: .max)
        source = try box.decode(Source.self, forKey: .source)
        defaultValue = try box.decodeIfPresent(String.self, forKey: .default)
        takesEffect = try box.decodeIfPresent(String.self, forKey: .takes_effect)
        command = try box.decodeIfPresent(String.self, forKey: .command)
        let said = try box.decodeIfPresent(String.self, forKey: .value)
        error = try box.decodeIfPresent(String.self, forKey: .error)
        value = said
        // A key itself must never come this way. If it ever does, it goes no further than here.
        if kind == .key, let said, ![Self.keyWords.stored, Self.keyWords.none].contains(said) {
            value = nil
            error = SettingsWords.keyStateUnknown
        }
    }

    var control: Control {
        guard !isShownOnly, section != .fixed, error == nil, let value else { return .shown }
        switch kind {
        case .bool:
            guard choices.count == 2, let place = choices.firstIndex(of: value) else { return .shown }
            return .onOff(isOn: place == 0)
        case .choice: return choices.isEmpty ? .shown : .choice(choices.contains(value) ? choices : [value] + choices)
        case .int: return .number
        case .text:
            if id == AgentModel.rowID, place == .team {
                let models = AgentModel.read(value)
                return models.isEmpty ? .shown : .agentModels(models)
            }
            // A list that makes no sense stays plain text, so the person can see and mend it.
            guard id == GitHubSettings.logins, let logins = GitHubLogins(value) else { return .text }
            return .logins(logins)
        case .key: return .key(isStored: value == Self.keyWords.stored)
        case .info: return .shown
        }
    }

    /// Every change that goes through Wolfmux takes one touch. The app keeps its own few options itself.
    var needsTouch: Bool { place != .app }

    /// Whether the value shown was set right here, so that "Back to default" takes it away.
    func isOwn(at shown: SettingsPlace) -> Bool {
        source == .own || (source == .project && shown.team == nil)
    }

    func reading(_ now: SettingsReadBack) -> SettingsRow {
        var row = self
        (row.value, row.source, row.error) = (now.value, now.source, nil)
        return row
    }
}

/// The sections of the approved list, by their numbers there, in the order of the window. Wolfmux names
/// GitHub's rows in section 7, for the sake of older apps; this one gives them their own.
enum SettingsSection: Int, Decodable, CaseIterable, Identifiable, Sendable {
    case providers = 1, models, safety, teams, context, notifications, appearance, github = 11, disk = 8, advanced, fixed

    var id: Int { rawValue }
}

struct SettingsList: Sendable {
    let rows: [SettingsRow]
    /// Rows of the answer that made no sense. The others are shown all the same.
    let unreadable: Int

    private struct Answer: Decodable {
        struct Project: Decodable { let root: String }
        let version: Int
        let team: String?
        let project: Project?
        let rows: [Lossy<SettingsRow>]
    }

    /// Refuses an answer about another team or project: its values would stand under the wrong name.
    static func read(_ data: Data, for place: SettingsPlace) throws -> SettingsList {
        guard let version = try? JSONDecoder().decode(VersionOnly.self, from: data).version else {
            throw SettingsProblem(SettingsWords.listUnreadable)
        }
        guard version == 1 else { throw SettingsProblem(SettingsWords.listTooNew) }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else {
            throw SettingsProblem(SettingsWords.listUnreadable)
        }
        let isSameProject = place.project.map { real($0.root) } == answer.project.map { real($0.root) }
        guard answer.team == place.team, isSameProject || place.project == nil else {
            throw SettingsProblem(SettingsWords.listOfAnother)
        }
        var seen = Set<String>()
        let rows = answer.rows.compactMap(\.value).filter { seen.insert($0.id).inserted }
        return SettingsList(rows: rows, unreadable: answer.rows.count - rows.count)
    }

    static func readPlaces(_ data: Data) throws -> [SettingsPlace] {
        struct Team: Decodable { let root: String, project: String, team: String }
        guard let teams = try? JSONDecoder().decode([Lossy<Team>].self, from: data) else {
            throw SettingsProblem(SettingsWords.teamsUnreadable)
        }
        return teams.compactMap(\.value).map {
            SettingsPlace(project: .init(root: $0.root, name: $0.project), team: $0.team)
        }
    }

    private struct VersionOnly: Decodable { let version: Int }

    private static func real(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    }
}

/// One bad element of an array does not spoil the rest.
private struct Lossy<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

extension String {
    private static let longest = 600

    /// For showing only: one line, without characters that hide or reorder the others.
    var plain: String {
        let clean = shown(marksUnseen: false)
        return clean.count > String.longest ? clean.prefix(String.longest) + "…" : clean
    }

    /// For what a finger allows: never cut, and a character that would not be seen has a mark in its place.
    var visible: String { shown(marksUnseen: true) }

    private func shown(marksUnseen: Bool) -> String {
        let hidden: Set<Unicode.GeneralCategory> = [
            .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator]
        return String(String.UnicodeScalarView(unicodeScalars.map {
            hidden.contains($0.properties.generalCategory) ? " "
                : marksUnseen && $0.properties.isDefaultIgnorableCodePoint ? "\u{FFFD}" : $0
        }))
    }
}
