import Foundation

// The Map reports which GitHub account read each repository. Settings can save an optional override.

enum GitHubSettings {
    static let alerts = "WOLFMUX_MAP_GITHUB"
    static let logins = "WOLFMUX_MAP_GITHUB_LOGINS"
    static let ids: Set<String> = [alerts, logins]
}

/// Optional overrides in the form `owner/name=login,…`.
struct GitHubLogins: Equatable, Sendable {
    /// Wolfmux takes no longer value.
    static let longest = 1000

    struct Entry: Equatable, Sendable {
        let repository: String
        let login: String
    }

    let entries: [Entry]

    /// Nil when any part of it is not of that form, or a repository is there twice.
    init?(_ value: String) {
        guard !value.isEmpty else {
            entries = []
            return
        }
        var read: [Entry] = []
        for part in value.split(separator: ",", omittingEmptySubsequences: false) {
            let sides = part.split(separator: "=", omittingEmptySubsequences: false).map(String.init)
            guard sides.count == 2, GitHubName.isRepository(sides[0]), GitHubName.isLogin(sides[1]) else { return nil }
            read.append(Entry(repository: sides[0], login: sides[1]))
        }
        guard Set(read.map { $0.repository.lowercased() }).count == read.count else { return nil }
        entries = read
    }

    private init(entries: [Entry]) {
        self.entries = entries.sorted { $0.repository.lowercased() < $1.repository.lowercased() }
    }

    var value: String { entries.map { "\($0.repository)=\($0.login)" }.joined(separator: ",") }

    /// GitHub sees no difference between large and small letters in these names.
    func login(for repository: String) -> String? {
        entries.first { $0.repository.lowercased() == repository.lowercased() }?.login
    }

    /// No override means choosing an account automatically.
    func with(_ login: String?, for repository: String) -> GitHubLogins {
        let others = entries.filter { $0.repository.lowercased() != repository.lowercased() }
        return GitHubLogins(entries: others + (login.map { [Entry(repository: repository, login: $0)] } ?? []))
    }

    /// Those with a login of their own and those the map knows, each once.
    func repositories(and known: [String]) -> [String] {
        let own = entries.map(\.repository)
        var seen = Set(own.map { $0.lowercased() })
        return (own + known.filter { seen.insert($0.lowercased()).inserted }).sorted { $0.lowercased() < $1.lowercased() }
    }
}

struct GitHubRepository: Equatable, Sendable {
    enum LoginSource: String, Sendable { case detected, set }

    let name: String
    let state: String?
    let login: String?
    let source: LoginSource?
    /// The login whose sign-in expired, even if another account can read.
    var refused: String?

    var accountDescription: String? {
        if state == "expired" { return SettingsWords.expiredGitHubSignIn(refused) }
        if let login, let source {
            let account = SettingsWords.githubAccount(login, source: source)
            if state == "ok", let refused {
                return account + "\nThe GitHub sign-in of \(refused) has expired. Sign in again on this Mac."
            }
            return account
        }
        switch state {
        case "no_account": return SettingsWords.noGitHubAccount
        case "no_access": return SettingsWords.noGitHubAccess
        default: return nil
        }
    }
}

/// Repository names and the last login that read each of them.
protocol GitHubRepositories: Sendable {
    func known() async -> [GitHubRepository]
}

struct NoRepositories: GitHubRepositories {
    func known() async -> [GitHubRepository] { [] }
}

/// The repositories in the map's own snapshot. An older server, or one with the alerts off, names none.
struct MapRepositories: GitHubRepositories {
    private static let target = "/api/snapshot"
    let channel: Channel

    func known() async -> [GitHubRepository] {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async {
                let reply = try? channel.send(method: "GET", target: MapRepositories.target, headers: [], body: Data(), asker: .app)
                done.resume(returning: reply.map { $0.status == 200 ? MapRepositories.accounts(in: $0.body) : [] } ?? [])
            }
        }
    }

    static func accounts(in snapshot: Data) -> [GitHubRepository] {
        struct Snapshot: Decodable {
            struct GitHub: Decodable { let repos: [Repository]? }
            struct Repository: Decodable {
                let repo: String?
                let state: String?
                let login: String?
                let login_source: String?
                let refused_login: String?
            }
            let github: GitHub?
        }
        let repositories = (try? JSONDecoder().decode(Snapshot.self, from: snapshot))?.github?.repos ?? []
        return repositories.compactMap { row in
            guard let name = row.repo, GitHubName.isRepository(name) else { return nil }
            let login = row.login.flatMap { GitHubName.isLogin($0) ? $0 : nil }
            let source = login == nil ? nil : row.login_source.flatMap(GitHubRepository.LoginSource.init(rawValue:))
            return GitHubRepository(name: name, state: row.state, login: source == nil ? nil : login, source: source,
                                    refused: row.refused_login.flatMap { GitHubName.isLogin($0) ? $0 : nil })
        }
    }
}

/// The two fields for a repository the map does not know.
struct NewLogin: Equatable {
    var repository = ""
    var login = ""
}

extension SettingsStore {
    /// The person removed the override.
    func useAutomaticLogin(_ row: SettingsRow, _ logins: GitHubLogins, for repository: String) {
        loginDrafts[repository] = nil
        if logins.login(for: repository) != nil { save(logins.with(nil, for: repository), of: row) }
    }

    func saveLogin(_ row: SettingsRow, _ logins: GitHubLogins, for repository: String) {
        guard let typed = loginDrafts[repository] else { return }
        save(typed, for: repository, in: logins, of: row)
    }

    func addLogin(_ row: SettingsRow, _ logins: GitHubLogins) {
        let repository = newLogin.repository.trimmingCharacters(in: .whitespaces)
        guard GitHubName.isRepository(repository) else { return tell(row, .problem(SettingsWords.badRepository)) }
        save(newLogin.login, for: repository, in: logins, of: row)
    }

    private func save(_ typed: String, for repository: String, in logins: GitHubLogins, of row: SettingsRow) {
        let login = typed.trimmingCharacters(in: .whitespaces)
        guard GitHubName.isLogin(login) else { return tell(row, .problem(SettingsWords.badLogin)) }
        save(logins.with(login, for: repository), of: row)
    }

    private func save(_ logins: GitHubLogins, of row: SettingsRow) {
        guard logins.value.count <= GitHubLogins.longest else { return tell(row, .problem(SettingsWords.tooManyLogins)) }
        // Wolfmux knows no empty value: without a login of its own for any repository the setting goes away.
        if logins.entries.isEmpty { goBack(row) } else { change(row, to: logins.value) }
    }

    /// One change writes the whole list. Built on an older one, it would take away what came in meanwhile.
    func isMoved(_ touch: SettingsTouch, _ row: SettingsRow) -> Bool {
        guard case .logins(let shown) = row.control else { return false }
        // Not a list: the question then says in words that nothing is set.
        return (GitHubLogins(touch.from)?.entries ?? []) != shown.entries
    }

    /// What was typed for another repository stays.
    func forgetLogins(savedIn value: String) {
        guard let saved = GitHubLogins(value) else { return }
        loginDrafts = loginDrafts.filter { saved.login(for: $0.key) != $0.value.trimmingCharacters(in: .whitespaces) }
        let new = (newLogin.repository.trimmingCharacters(in: .whitespaces), newLogin.login.trimmingCharacters(in: .whitespaces))
        if saved.login(for: new.0) == new.1 { newLogin = NewLogin() }
    }
}
