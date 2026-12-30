import Foundation

// The section "GitHub" of the settings, against made-up rows and a made-up snapshot.

private func expect(_ holds: Bool, _ what: String) {
    if !holds { fail(what) }
}

struct MadeUpRepositories: GitHubRepositories {
    func known() async -> [String] { ["example-org/shop", "Example-Org/Site"] }
}

@MainActor
enum GitHubChecks {
    /// For the pictures: one repository on the active login, one with its own, one being typed.
    static let show: @MainActor (SettingsStore) async -> Void = { store in
        store.section = .github
        store.loginDrafts["example-org/shop"] = "made-up"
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
        expect(list.with(nil, for: "a/.GitHub").value == "z/one=first", "the active login does not take the entry away")
        expect(list.repositories(and: ["Z/one", "m/n", "M/N"]) == ["A/.github", "m/n", "z/one"], "\(list.repositories(and: ["Z/one", "m/n", "M/N"]))")
        expect(GitHubLogins("")?.value == "", "nothing set is not an empty list")
    }

    private static func snapshot() throws {
        let example = #"{"github":{"on":true,"repos":[{"repo":"o/n","x":1},{"repo":null},{"repo":"o/../n"},{"repo":"o/n=l"}]},"projects":[]}"#
        expect(MapRepositories.names(in: Data(example.utf8)) == ["o/n"], "names from the snapshot")
        for other in ["{}", #"{"github":{"on":false}}"#, #"{"github":7}"#, "no"] {
            expect(MapRepositories.names(in: Data(other.utf8)).isEmpty, "names from \(other)")
        }
    }

    private static func rows(_ fixture: String) async throws {
        let (_, store) = await SettingsWindowChecks.opened(fixture, github: MadeUpRepositories())
        let shown = store.groups(of: .github).flatMap(\.rows).map(\.id)
        expect(shown == [GitHubSettings.alerts, GitHubSettings.logins], "the section shows \(shown)")
        expect(!store.groups(of: .appearance).flatMap(\.rows).contains { GitHubSettings.ids.contains($0.id) }, "a GitHub row stands twice")
        let alerts = SettingsWindowChecks.row(GitHubSettings.alerts, in: store)
        expect(alerts.help == "Asks GitHub about once a minute, with the login already on this Mac.", alerts.help)
        expect(alerts.control == .onOff(isOn: false), "the alerts are not off by default")
        expect(logins(in: store).repositories(and: store.repositories) == ["example-org/shop", "example-org/site"], "repositories")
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

        let on = await touched("alerts") { store.change(SettingsWindowChecks.row(GitHubSettings.alerts, in: store), to: "on") }
        expect(on == "on", on)

        store.loginDrafts = ["example-org/shop": " third ", "example-org/site": "half-typed"]
        var said = await touched("a login") { store.saveLogin(row(), logins(in: store), for: "example-org/shop") }
        expect(said == "example-org/shop=third,example-org/site=made-up-second", said)
        expect(store.loginDrafts == ["example-org/site": "half-typed"], "drafts after saving: \(store.loginDrafts)")

        store.newLogin = NewLogin(repository: "made-up/new", login: "fourth")
        said = await touched("a new repository") { store.addLogin(row(), logins(in: store)) }
        expect(said == "example-org/shop=third,example-org/site=made-up-second,made-up/new=fourth", said)
        expect(store.newLogin == NewLogin(), "the fields keep a saved repository")

        for repository in ["example-org/shop", "example-org/site"] {
            said = await touched("active login") { store.useActiveLogin(row(), logins(in: store), for: repository) }
        }
        expect(said == "made-up/new=fourth", said)
        said = await touched("the last one") { store.useActiveLogin(row(), logins(in: store), for: "made-up/new") }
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
        store.useActiveLogin(row(), logins(in: store), for: "example-org/shop")
        expect(made.writes.count == count && store.loginDrafts["example-org/shop"] == nil, "the active login again is a change")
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
