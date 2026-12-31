import SwiftUI

/// The reported account is read-only. Editing an override is a separate action.
struct SettingsLogins: View {
    @ObservedObject var store: SettingsStore
    let row: SettingsRow
    let logins: GitHubLogins
    let hint: String
    let canChange: Bool

    var body: some View {
        let names = logins.repositories(and: store.repositories.map(\.name))
        VStack(alignment: .leading, spacing: SettingsLayout.factGap) {
            if names.isEmpty { accountText(SettingsWords.lookingForLogin) }
            ForEach(names, id: \.self) { repository($0) }
            if canChange {
                DisclosureGroup(SettingsWords.addRepository) { newRepository }
                    .font(SettingsLayout.help)
            }
        }
        .padding(.vertical, SettingsLayout.lineGap)
        .accessibilityHint(hint)
        .task { await store.watchRepositories() }
    }

    private func repository(_ name: String) -> some View {
        let override = logins.login(for: name)
        let reported = store.repositories.first { $0.name.lowercased() == name.lowercased() }
        let description = reported?.accountDescription ?? override.map { SettingsWords.githubAccount($0, source: .set) }
            ?? SettingsWords.lookingForLogin
        return VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
            Text(verbatim: name).textSelection(.enabled)
            accountText(description)
            if canChange {
                if store.loginDrafts[name] != nil { editor(for: name, override: override) }
                else {
                    HStack(alignment: .firstTextBaseline) {
                        Button(SettingsWords.otherLogin) { store.loginDrafts[name] = override ?? "" }
                            .accessibilityLabel(SettingsWords.of(SettingsWords.otherLogin, name))
                        if override != nil {
                            Button(SettingsWords.automaticLogin) { store.useAutomaticLogin(row, logins, for: name) }
                                .accessibilityLabel(SettingsWords.of(SettingsWords.automaticLogin, name))
                        }
                    }
                    .font(SettingsLayout.help)
                    .buttonStyle(.link)
                }
            }
        }
    }

    private func accountText(_ description: String) -> some View {
        Text(verbatim: description).font(SettingsLayout.help).foregroundStyle(.secondary).textSelection(.enabled)
    }

    private func editor(for name: String, override: String?) -> some View {
        let typed = Binding(get: { store.loginDrafts[name] ?? "" }, set: { store.loginDrafts[name] = $0 })
        return HStack(alignment: .firstTextBaseline) {
            field(SettingsWords.login, label: SettingsWords.of(SettingsWords.login, name), text: typed)
                .onSubmit { store.saveLogin(row, logins, for: name) }
            Button(SettingsWords.save) { store.saveLogin(row, logins, for: name) }
                .disabled(typed.wrappedValue.isEmpty || typed.wrappedValue == override)
                .accessibilityLabel(SettingsWords.of(SettingsWords.save, name))
            Button(SettingsWords.cancel) { store.loginDrafts[name] = nil }
        }
    }

    private var newRepository: some View {
        HStack(alignment: .firstTextBaseline) {
            field(SettingsWords.repository, label: SettingsWords.repositoryToAdd, text: $store.newLogin.repository)
            field(SettingsWords.login, label: SettingsWords.loginToAdd, text: $store.newLogin.login)
                .onSubmit { store.addLogin(row, logins) }
            Button(SettingsWords.add) { store.addLogin(row, logins) }
                .disabled(store.newLogin.repository.isEmpty || store.newLogin.login.isEmpty)
                .accessibilityLabel(SettingsWords.addRepository)
        }
    }

    private func field(_ prompt: String, label: String, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: Text(prompt))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: SettingsLayout.textField)
    }
}
