import Foundation

/// Where the window reads from. It cannot change anything.
protocol SettingsSource: Sendable {
    /// Every team of this Mac.
    func places() async throws -> [SettingsPlace]
    func list(for place: SettingsPlace) async throws -> SettingsList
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
