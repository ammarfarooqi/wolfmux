import Foundation

// The section "GitHub" of the settings, against made-up rows and a made-up snapshot.

private func expect(_ holds: Bool, _ what: String) {
    if !holds { fail(what) }
}

struct MadeUpRepositories: GitHubRepositories {
    func known() async -> [GitHubRepository] {
        [GitHubRepository(name: "example-org/shop", state: "ok", login: "example-reader", source: .detected),
         GitHubRepository(name: "Example-Org/Site", state: "ok", login: "made-up-second", source: .set)]
    }
}

@MainActor
enum GitHubChecks {
    /// For the pictures: one detected account and one override, with editing closed.
    static let show: @MainActor (SettingsStore) async -> Void = { store in
        store.section = .github
    }

    static func run(_ fixture: String) async throws {
        values()
        try snapshot()
        try await rows(fixture)
        try await changes(fixture)
        await refusals(fixture)
        print("settings of GitHub changed")
    }

    private static func values() {
        for bad in ["o/n", "o/n=", "=l", "o/n=l,", ",o/n=l", "o/n=l,,p/q=l", "o/n=l, p/q=l", " o/n=l", "o/n=l=m", "o=l", "o/n/x=l",
                    "o/..=l", "o/.=l", "-o/n=l", "o/n=-l", "o/n=l m", "o/n=l\n", "o/%6E=l", "\u{FC}/n=l", "o/n=a,O/N=b"] {
            expect(GitHubLogins(bad) == nil, "a list of logins that is none: \(bad)")
        }
        guard let list = GitHubLogins("z/one=first,A/.github=second_x") else { fail("a good list is refused") }
        expect(list.login(for: "Z/One") == "first" && list.login(for: "z/two") == nil, "a login is not found")
        expect(list.with("third", for: "Z/ONE").value == "A/.github=second_x,Z/ONE=third", "not one entry per repository, in order")
        expect(list.with(nil, for: "a/.GitHub").value == "z/one=first", "automatic selection does not take the entry away")
        expect(list.repositories(and: ["Z/one", "m/n", "M/N"]) == ["A/.github", "m/n", "z/one"], "\(list.repositories(and: ["Z/one", "m/n", "M/N"]))")
        expect(GitHubLogins("")?.value == "", "nothing set is not an empty list")
    }

    private static func snapshot() throws {
        let example = #"""
        {"github":{"on":true,"repos":[
          {"repo":"o/n","state":"ok","login":"sample-reader","login_source":"detected"},
          {"repo":"o/fallback","state":"ok","login":"sample-reader","login_source":"detected","refused_login":"old-reader"},
          {"repo":"o/m","state":"ok","login":"chosen-reader","login_source":"set"},
          {"repo":"o/private","state":"no_account","login":null,"login_source":null},
          {"repo":"o/limited","state":"no_access","login":null,"login_source":null},
          {"repo":"o/older"},
          {"repo":"o/expired","state":"expired","login":"sample-reader","login_source":"detected","refused_login":"old-reader"},
          {"repo":"o/unnamed","state":"expired","refused_login":"invalid name"},
          {"repo":"o/invalid","login":"invalid name","login_source":"detected"},
          {"repo":null},{"repo":"o/../n"},{"repo":"o/n=l"}
        ]},"projects":[]}
        """#
        let accounts = MapRepositories.accounts(in: Data(example.utf8))
        expect(accounts.map(\.name) == ["o/n", "o/fallback", "o/m", "o/private", "o/limited", "o/older", "o/expired", "o/unnamed", "o/invalid"], "repository names")
        expect(accounts.map(\.accountDescription) == ["sample-reader, found automatically",
               "sample-reader, found automatically\nThe GitHub sign-in of old-reader has expired. Sign in again on this Mac.",
               "chosen-reader, set by you",
               "No signed-in account can see this repository.", "The account you chose cannot see this repository.", nil,
               "The GitHub sign-in of old-reader has expired. Run gh auth login on this Mac.",
               "A GitHub sign-in has expired. Run gh auth login on this Mac.", nil],
               "repository account descriptions")
        for other in ["{}", #"{"github":{"on":false}}"#, #"{"github":7}"#, "no"] {
            expect(MapRepositories.accounts(in: Data(other.utf8)).isEmpty, "names from \(other)")
        }
    }

    private static func rows(_ fixture: String) async throws {
        let (made, store) = await SettingsWindowChecks.opened(fixture, github: MadeUpRepositories())
        let shown = store.groups(of: .github).flatMap(\.rows).map(\.id)
        expect(shown == [GitHubSettings.alerts, GitHubSettings.logins], "the section shows \(shown)")
        expect(!store.groups(of: .appearance).flatMap(\.rows).contains { GitHubSettings.ids.contains($0.id) }, "a GitHub row stands twice")
        let alerts = SettingsWindowChecks.row(GitHubSettings.alerts, in: store)
        expect(alerts.help == "Checks pull requests using a GitHub account found on this Mac.", alerts.help)
        expect(alerts.control == .onOff(isOn: true), "the alerts are not on by default")
        expect(logins(in: store).repositories(and: store.repositories.map(\.name)) == ["example-org/shop", "example-org/site"], "repositories")
        made.moves(GitHubSettings.logins, to: "")
        await store.readAgain()
        expect(logins(in: store).entries.isEmpty && store.repositories.first?.accountDescription == "example-reader, found automatically",
               "automatic account missing when there are no overrides")
        store.close()
    }

    private static func logins(in store: SettingsStore) -> GitHubLogins {
        guard case .logins(let logins) = SettingsWindowChecks.row(GitHubSettings.logins, in: store).control else { fail("no list of logins") }
        return logins
    }

    /// Every change asks for the finger first, and only then counts.
    private static func changes(_ fixture: String) async throws {
        let (made, store) = await SettingsWindowChecks.opened(fixture, github: MadeUpRepositories())
        func touched(_ what: String, _ change: () -> Void) async -> String {
            let before = made.writes.count
            change()
            await store.settled()
            expect(store.asking != nil && made.writes.count == before + 1 && !made.writes[before].hadTouch, "\(what): no question first")
            store.useTouch()
            await store.settled()
            expect(store.asking == nil && made.writes.count == before + 2 && made.writes[before + 1].hadTouch, "\(what): not one touch")
            expect(made.writes[before + 1].change.place == .thisMac, "\(what): for \(made.writes[before + 1].change.place)")
            return SettingsWindowChecks.word(of: made.writes[before + 1].change)
        }
        let row = { SettingsWindowChecks.row(GitHubSettings.logins, in: store) }

        let off = await touched("alerts") { store.change(SettingsWindowChecks.row(GitHubSettings.alerts, in: store), to: "off") }
        expect(off == "off", off)

        store.loginDrafts = ["example-org/shop": " third ", "example-org/site": "half-typed"]
        var said = await touched("a login") { store.saveLogin(row(), logins(in: store), for: "example-org/shop") }
        expect(said == "example-org/shop=third,example-org/site=made-up-second", said)
        expect(store.loginDrafts == ["example-org/site": "half-typed"], "drafts after saving: \(store.loginDrafts)")

        store.newLogin = NewLogin(repository: "made-up/new", login: "fourth")
        said = await touched("a new repository") { store.addLogin(row(), logins(in: store)) }
        expect(said == "example-org/shop=third,example-org/site=made-up-second,made-up/new=fourth", said)
        expect(store.newLogin == NewLogin(), "the fields keep a saved repository")

        for repository in ["example-org/shop", "example-org/site"] {
            said = await touched("automatic login") { store.useAutomaticLogin(row(), logins(in: store), for: repository) }
        }
        expect(said == "made-up/new=fourth", said)
        said = await touched("the last one") { store.useAutomaticLogin(row(), logins(in: store), for: "made-up/new") }
        expect(said == "back to default" && logins(in: store).entries.isEmpty, said)

        // A login added elsewhere must not get lost under the list on the screen.
        made.moves(GitHubSettings.logins, to: "other/one=somebody")
        store.loginDrafts["example-org/shop"] = "third"
        store.saveLogin(row(), logins(in: store), for: "example-org/shop")
        await store.settled()
        expect(store.asking == nil && store.notes[GitHubSettings.logins] == .problem(SettingsWords.loginsMoved), "an old list asks for a finger")
        said = await touched("again") { store.saveLogin(row(), logins(in: store), for: "example-org/shop") }
        expect(said == "example-org/shop=third,other/one=somebody", said)

        // A list that makes no sense is plain text, and emptying it takes it away.
        made.moves(GitHubSettings.logins, to: "o/n=a,o/n=b")
        await store.readAgain()
        expect(row().control == .text, "a broken list is shown as a good one")
        store.drafts[GitHubSettings.logins] = " "
        said = await touched("an emptied text") { store.saveDraft(of: row()) }
        expect(said == "back to default", said)

        let count = made.writes.count
        store.loginDrafts["example-org/shop"] = "x"
        store.useAutomaticLogin(row(), logins(in: store), for: "example-org/shop")
        expect(made.writes.count == count && store.loginDrafts["example-org/shop"] == nil, "automatic selection again is a change")
        store.close()
    }

    private static func refusals(_ fixture: String) async {
        let (made, store) = await SettingsWindowChecks.opened(fixture)
        let row = SettingsWindowChecks.row(GitHubSettings.logins, in: store)
        func refused(_ why: String, _ change: () -> Void) {
            change()
            expect(store.notes[row.id] == .problem(why), "said \(String(describing: store.notes[row.id])), not \(why)")
        }
        for login in ["a b", "a,p/q=b", "a=b", "-a", "a/b", "\u{FC}", String(repeating: "a", count: 40)] {
            refused(SettingsWords.badLogin) {
                store.loginDrafts["o/n"] = login
                store.saveLogin(row, logins(in: store), for: "o/n")
            }
        }
        for repository in ["", "shop", "https://github.com/o/n", "o/n/x", "o/..", "o/n=l"] {
            refused(SettingsWords.badRepository) {
                store.newLogin = NewLogin(repository: repository, login: "good")
                store.addLogin(row, logins(in: store))
            }
        }
        let many = (0..<60).map { "example-org/repository-\($0)=l" }.joined(separator: ",")
        guard let full = GitHubLogins(many) else { fail("a long list is refused") }
        refused(SettingsWords.tooManyLogins) {
            store.newLogin = NewLogin(repository: "o/n", login: "good")
            store.addLogin(row, full)
        }
        expect(made.writes.isEmpty && store.asking == nil, "a wrong name reached Wolfmux")
        store.close()
        expect(store.loginDrafts.isEmpty && store.newLogin == NewLogin(), "what was typed outlives the window")
    }
}
