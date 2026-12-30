import SwiftUI

/// Per repository: the active login, or a login name the person types. Every change goes the way of all others.
struct SettingsLogins: View {
    @ObservedObject var store: SettingsStore
    let row: SettingsRow
    let logins: GitHubLogins
    let hint: String

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.factGap) {
            ForEach(logins.repositories(and: store.repositories), id: \.self) { repository($0) }
            newRepository
        }
        .padding(.vertical, SettingsLayout.lineGap)
        .accessibilityHint(hint)
    }

    private func repository(_ name: String) -> some View {
        let isOther = Binding(
            get: { logins.login(for: name) != nil || store.loginDrafts[name] != nil },
            set: { wanted in
                if wanted { store.loginDrafts[name] = logins.login(for: name) ?? "" } else { store.useActiveLogin(row, logins, for: name) }
            })
        return VStack(alignment: .trailing, spacing: SettingsLayout.lineGap) {
            HStack(alignment: .firstTextBaseline) {
                Text(verbatim: name).textSelection(.enabled)
                Spacer(minLength: SettingsLayout.factGap)
                Picker(name, selection: isOther) {
                    Text(SettingsWords.activeLogin).tag(false)
                    Text(SettingsWords.otherLogin).tag(true)
                }
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel(name)
            }
            if isOther.wrappedValue {
                HStack(alignment: .firstTextBaseline) {
                    let typed = Binding(get: { store.loginDrafts[name] ?? logins.login(for: name) ?? "" }, set: { store.loginDrafts[name] = $0 })
                    field(SettingsWords.login, label: SettingsWords.of(SettingsWords.login, name), text: typed)
                        .onSubmit { store.saveLogin(row, logins, for: name) }
                    Button(SettingsWords.save) { store.saveLogin(row, logins, for: name) }
                        .disabled(typed.wrappedValue.isEmpty || typed.wrappedValue == logins.login(for: name))
                        .accessibilityLabel(SettingsWords.of(SettingsWords.save, name))
                }
            }
        }
    }

    private var newRepository: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
            Text(SettingsWords.addRepository).font(SettingsLayout.help).foregroundStyle(.secondary).accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline) {
                field(SettingsWords.repository, label: SettingsWords.repositoryToAdd, text: $store.newLogin.repository)
                field(SettingsWords.login, label: SettingsWords.loginToAdd, text: $store.newLogin.login)
                    .onSubmit { store.addLogin(row, logins) }
                Button(SettingsWords.add) { store.addLogin(row, logins) }
                    .disabled(store.newLogin.repository.isEmpty || store.newLogin.login.isEmpty)
                    .accessibilityLabel(SettingsWords.addRepository)
            }
        }
    }

    private func field(_ prompt: String, label: String, text: Binding<String>) -> some View {
        TextField(label, text: text, prompt: Text(prompt))
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .frame(maxWidth: SettingsLayout.textField)
            .accessibilityLabel(label)
    }
}
