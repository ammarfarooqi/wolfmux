import AppKit
import SwiftUI

/// One option: its name and help, its control, and the quiet facts under them.
struct SettingsRowView: View {
    @ObservedObject var store: SettingsStore
    let row: SettingsRow

    private var name: String { row.name.plain }
    private var isChangeable: Bool { store.canChange(row) }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
            HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.factGap) {
                VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
                    Text(verbatim: name)
                    if row.help != row.name {
                        Text(verbatim: row.help.plain).font(SettingsLayout.help).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                SettingsControl(store: store, row: row, hint: hint)
            }
            if case .logins(let logins) = row.control {
                SettingsLogins(store: store, row: row, logins: logins, hint: hint, canChange: isChangeable).disabled(store.isBusy)
            }
            if case .agentModels(let agents) = row.control, isChangeable {
                SettingsAgentModels(store: store, row: row, agents: agents, hint: hint).id(store.place)
            }
            facts
            if store.canGoBack(row) {
                Button(SettingsWords.backToDefault) { store.goBack(row) }
                    .controlSize(.small)
                    .disabled(store.isBusy)
                    .accessibilityLabel(SettingsWords.backToDefault(of: row.name))
            }
            if isLocked { lock }
            note
        }
        .padding(.vertical, SettingsLayout.lineGap)
    }

    /// Something a person could change in principle, but not with this build.
    private var isLocked: Bool {
        !isChangeable && !row.isShownOnly && row.section != .fixed && row.kind != .info && row.id != AgentModel.rowID
    }

    private var asksForTouch: Bool { isChangeable && row.needsTouch }

    private var facts: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
            ForEach(factLines, id: \.self) { Text(verbatim: $0) }
            if asksForTouch {
                Label(SettingsWords.needsTouch, systemImage: "touchid")
            }
            Text(verbatim: SettingsWords.realName(row.id)).font(SettingsLayout.realName).textSelection(.enabled)
        }
        .font(SettingsLayout.fact)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
    }

    private var factLines: [String] {
        guard !row.isShownOnly, row.section != .fixed else { return [] }
        let isKey = row.kind == .key
        let source = isKey || row.value == nil ? nil : SettingsWords.source(row, at: store.place)
        let defaultValue = row.defaultValue.map { SettingsMapPreferences.Option(rawValue: row.id)?.label(for: $0) ?? $0 }
        let other = isKey || row.id == GitHubSettings.logins || row.id == AgentModel.rowID || row.source == .default
            ? nil : defaultValue.map(SettingsWords.defaultIs)
        return [
            [SettingsWords.forWhom(row, at: store.place), source, other].compactMap { $0 }.joined(separator: " · "),
            effect,
        ].compactMap { $0 }
    }

    private var effect: String? {
        guard let when = row.takesEffect, !when.isEmpty, when != "-" else { return nil }
        return SettingsWords.takesEffect(when)
    }

    private var hint: String {
        ([row.help.plain] + factLines + (asksForTouch ? [SettingsWords.needsTouch] : [])).joined(separator: ". ")
    }

    @ViewBuilder private var lock: some View {
        if let command = row.command {
            VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
                Label(SettingsWords.inTerminal, systemImage: "lock").font(SettingsLayout.fact).foregroundStyle(.secondary)
                SettingsCommand(command: command, name: name)
            }
        } else {
            Label(SettingsWords.nextVersion, systemImage: "lock").font(SettingsLayout.fact).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var note: some View {
        if store.working == row.id {
            Text(SettingsWords.saving).font(SettingsLayout.help).foregroundStyle(.secondary)
        } else if let note = store.notes[row.id] {
            Label { Text(verbatim: note.text.plain) } icon: {
                Image(systemName: note.isSaved ? "checkmark.circle" : "exclamationmark.triangle")
            }
            .font(SettingsLayout.help)
        }
        if SettingsMapPreferences.option(for: row) == .scene, store.pendingScene != nil {
            Text("Changing the scene discards unsent text.").font(SettingsLayout.help)
            Button("Change anyway", role: .destructive) { store.changeSceneAnyway(row) }
                .controlSize(.small)
                .disabled(store.isBusy)
                .accessibilityHint("Discards unsent text on the Map.")
        }
        if let error = row.error {
            Label { Text(verbatim: error.plain) } icon: { Image(systemName: "exclamationmark.triangle") }
                .font(SettingsLayout.help)
        }
    }
}

/// The control that fits the kind of the row. It always shows the value Wolfmux gave, so a refused
/// change falls back by itself.
struct SettingsControl: View {
    @FocusState private var isKeyFocused: Bool
    @ObservedObject var store: SettingsStore
    let row: SettingsRow
    let hint: String

    private var name: String { row.name.plain }

    var body: some View {
        if case .logins = row.control {
            EmptyView()  // The per-repository accounts stand below the row heading.
        } else if store.canChange(row) {
            control
                .disabled(store.isBusy)
                .accessibilityHint(hint)
        } else {
            Text(verbatim: shownValue)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .accessibilityLabel("\(name): \(shownValue)")
        }
    }

    private var shownValue: String {
        guard let value = row.value else { return row.place == .app && row.error == nil ? "" : SettingsWords.unknownValue }
        if row.kind == .key { return value == SettingsRow.keyWords.stored ? SettingsWords.keyStored : SettingsWords.noKey }
        if row.id == AgentModel.rowID, value.isEmpty {
            return store.place.team == nil ? "Choose a team first." : "No agents to change."
        }
        if value.isEmpty { return row.source == .unset ? SettingsWords.noValue : SettingsWords.emptyValue }
        return value.plain
    }

    @ViewBuilder private var control: some View {
        switch row.control {
        case .onOff(let isOn):
            Toggle(name, isOn: Binding(get: { isOn }, set: { store.change(row, to: row.choices[$0 ? 0 : 1]) }))
                .toggleStyle(.switch)
                .labelsHidden()
                .accessibilityLabel(name)
        case .choice(let words):
            Picker(name, selection: Binding(get: { row.value ?? "" }, set: { store.change(row, to: $0) })) {
                ForEach(words, id: \.self) { word in
                    Text(verbatim: SettingsMapPreferences.Option(rawValue: row.id)?.label(for: word)
                         ?? (word.isEmpty ? SettingsWords.emptyValue : word.plain)).tag(word)
                }
            }
            .labelsHidden()
            .fixedSize()
        case .logins, .agentModels: EmptyView()  // The controls take the whole width below the heading.
        case .number: typed(width: SettingsLayout.numberField)
        case .text: typed(width: SettingsLayout.textField)
        case .key(let isStored): key(isStored: isStored)
        case .shown: EmptyView()
        }
    }

    private func typed(width: CGFloat) -> some View {
        HStack {
            TextField(name, text: Binding(get: { store.draft(of: row) }, set: { store.drafts[row.id] = $0 }))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: width)
                .onSubmit { store.saveDraft(of: row) }
            Button(SettingsWords.save) { store.saveDraft(of: row) }
                .disabled(store.draft(of: row) == row.value)
                .accessibilityLabel(SettingsWords.of(SettingsWords.save, name))
        }
    }

    private func key(isStored: Bool) -> some View {
        VStack(alignment: .trailing, spacing: SettingsLayout.lineGap) {
            Text(isStored ? SettingsWords.keyStored : SettingsWords.noKey).foregroundStyle(.secondary)
            SecureField(SettingsWords.of(SettingsWords.newKey, name), text: Binding(
                get: { store.typedKeys[row.id] ?? "" }, set: { store.typedKeys[row.id] = $0 }), prompt: Text(SettingsWords.newKey))
                .focused($isKeyFocused)
                .onChange(of: isKeyFocused) { _, focused in
                    if focused { store.startTypingKey(in: row) }
                }
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .frame(width: SettingsLayout.textField)
                .onSubmit { store.saveKey(of: row) }
            HStack {
                let save = isStored ? SettingsWords.replaceKey : SettingsWords.saveKey
                if isStored {
                    Button(SettingsWords.removeKey) { store.goBack(row) }
                        .accessibilityLabel(SettingsWords.of(SettingsWords.removeKey, name))
                }
                Button(save) { store.saveKey(of: row) }
                    .disabled((store.typedKeys[row.id] ?? "").isEmpty)
                    .accessibilityLabel(SettingsWords.of(save, name))
            }
        }
    }
}

/// A command for the terminal, to read and to copy. The app never runs it.
struct SettingsCommand: View {
    let command: String
    let name: String

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: command.visible).font(SettingsLayout.command).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Button(SettingsWords.copy, systemImage: "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command.visible, forType: .string)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help(SettingsWords.copy)
            .accessibilityLabel(SettingsWords.of(SettingsWords.copy, name))
        }
    }
}
