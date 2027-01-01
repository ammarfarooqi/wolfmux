import Foundation

/// Where the window reads from. It cannot change anything.
protocol SettingsSource: Sendable {
    /// Every team of this Mac.
    func places() async throws -> [SettingsPlace]
    func list(for place: SettingsPlace) async throws -> SettingsList
    func modelOptions(for role: String, at place: SettingsPlace) async throws -> AgentModelOptions
}

extension SettingsSource {
    func modelOptions(for role: String, at place: SettingsPlace) async throws -> AgentModelOptions {
        throw SettingsProblem(SettingsWords.listUnreadable)
    }
}

struct TeamctlSettings: SettingsSource {
    let teamctl: SettingsTeamctl
    var longest: TimeInterval = 30

    func places() async throws -> [SettingsPlace] {
        try SettingsList.readPlaces(await read(["teams", "--json"], in: nil))
    }

    func list(for place: SettingsPlace) async throws -> SettingsList {
        let team = place.team.map { ["--team", $0] } ?? []
        return try SettingsList.read(await read(["list", "--json"] + team, in: place.project?.root), for: place)
    }

    func modelOptions(for role: String, at place: SettingsPlace) async throws -> AgentModelOptions {
        guard AgentModel.knownRole(role), let root = place.project?.root, let team = place.team else {
            throw SettingsProblem(SettingsWords.listUnreadable)
        }
        let data = try await read(["list", "--json", "--models-for", role, "--team", team], in: root)
        let options = try JSONDecoder().decode(AgentModelOptions.self, from: data)
        guard options.role == role, options.team == team,
              URL(fileURLWithPath: options.root).resolvingSymlinksInPath() == URL(fileURLWithPath: root).resolvingSymlinksInPath() else {
            throw SettingsProblem(SettingsWords.listOfAnother)
        }
        return options
    }

    /// What teamctl says beside the list is not shown: it can name private paths.
    private func read(_ arguments: [String], in folder: String?) async throws -> Data {
        let said = try await teamctl.run(["setting"] + arguments, in: folder, limit: longest)
        guard said.isWhole, said.status == 0 else { throw SettingsProblem(SettingsWords.listUnreadable) }
        return said.output
    }
}

/// For a build without a teamctl.
struct NoSettings: SettingsSource {
    func places() async throws -> [SettingsPlace] { [] }
    func list(for place: SettingsPlace) async throws -> SettingsList { throw SettingsProblem(SettingsWords.listUnreadable) }
}
