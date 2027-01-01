import SwiftUI

/// The whole window: for whom, search and sections at the side, the options beside them.
struct SettingsWindowView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var typing: TypingSwitch

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(store: store).frame(width: SettingsLayout.sidebar)
            Divider()
            SettingsPane(store: store, typing: typing).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: SettingsLayout.smallest.width, maxWidth: .infinity,
               minHeight: SettingsLayout.smallest.height, maxHeight: .infinity)
        .sheet(item: Binding(get: { store.asking }, set: { if $0 == nil { store.cancelTouch() } })) { _ in
            SettingsTouchSheet(store: store).interactiveDismissDisabled(store.working != nil)
        }
    }
}

struct SettingsSidebar: View {
    @ObservedObject var store: SettingsStore
    @FocusState private var isInSearch: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.inset) {
            placePicker
            searchField
            List(selection: Binding<SettingsSection?>(
                get: { store.isSearching ? nil : store.section },
                set: { wanted in
                    guard let wanted else { return }
                    store.search = ""
                    store.section = wanted
                }
            )) {
                ForEach(SettingsSection.allCases) { section in
                    Label(SettingsWords.title(of: section), systemImage: SettingsWords.symbol(of: section)).tag(section)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .accessibilityLabel(SettingsWords.sections)
        }
        .padding(.top, SettingsLayout.inset)
    }

    private var placePicker: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
            Text(SettingsWords.picker).font(SettingsLayout.fact).foregroundStyle(.secondary).accessibilityHidden(true)
            Picker(SettingsWords.picker, selection: Binding(get: { store.place }, set: { place in Task { await store.choose(place) } })) {
                if store.projects.isEmpty { Text(SettingsWords.thisMac).tag(SettingsPlace.thisMac) }
                ForEach(store.projects, id: \.project) { one in
                    Section(one.project.name.plain) {
                        ForEach(one.places, id: \.self) { Text(verbatim: SettingsWords.place($0)).tag($0) }
                    }
                }
            }
            .labelsHidden()
            .disabled(store.isBusy)
            if let problem = store.teamsProblem {
                Text(verbatim: problem).font(SettingsLayout.fact).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, SettingsLayout.inset)
    }

    private var searchField: some View {
        HStack(spacing: SettingsLayout.lineGap) {
            TextField(SettingsWords.search, text: $store.search)
                .textFieldStyle(.roundedBorder)
                .focused($isInSearch)
                .onExitCommand { store.search = "" }
                .accessibilityLabel(SettingsWords.search)
            if store.isSearching {
                Button(SettingsWords.clearSearch, systemImage: "xmark.circle.fill") { store.search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, SettingsLayout.inset)
        .background {
            // Cmd-F goes to the field, as in other Mac windows.
            Button(SettingsWords.search) { isInSearch = true }.keyboardShortcut("f").focusable(false).opacity(0).accessibilityHidden(true)
        }
    }
}

struct SettingsPane: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var typing: TypingSwitch

    var body: some View {
        Form {
            // The switch stays in reach when the list cannot be read: turning it off must always work.
            if store.isSearching ? store.isTypingFound : store.section == .safety { TypingSection(typing: typing) }
            if !store.isSearching, store.section == .safety, let setup = TouchSetup.shared { TouchKeySection(setup: setup) }
            switch store.phase {
            case .loading:
                ProgressView(SettingsWords.loading).frame(maxWidth: .infinity)
            case .failed(let why):
                Section {
                    Label { Text(verbatim: why) } icon: { Image(systemName: "exclamationmark.triangle") }
                    Button(SettingsWords.tryAgain) { Task { await store.readAgain() } }
                }
            case .ready:
                groups
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var groups: some View {
        let groups = store.isSearching ? store.found : store.groups(of: store.section)
        ForEach(groups, id: \.section) { group in
            Section(SettingsWords.title(of: group.section)) {
                ForEach(group.rows) { SettingsRowView(store: store, row: $0) }
            }
        }
        if store.isSearching, groups.isEmpty, !store.isTypingFound {
            Text(verbatim: SettingsWords.nothingFound(store.search)).foregroundStyle(.secondary)
        }
        if !store.isSearching, groups.isEmpty, store.section != .safety {
            Text(SettingsWords.nothingHere).foregroundStyle(.secondary)
        }
        if store.unreadable > 0 {
            Text(SettingsWords.unreadable(store.unreadable)).foregroundStyle(.secondary)
        }
    }
}

/// "Let me type into agents". It has its own proof and its own server, so it is no row of the list.
struct TypingSection: View {
    @ObservedObject var typing: TypingSwitch

    var body: some View {
        Section {
            Toggle(isOn: Binding(get: { typing.isOn }, set: { wanted in Task { await typing.set(wanted) } })) {
                Text(SettingsWords.typingName)
                Text(SettingsWords.typingHelp)
            }
            .toggleStyle(.switch)
            .disabled(typing.isBusy)
            .accessibilityLabel(SettingsWords.typingName)
            .accessibilityHint(SettingsWords.typingHelp)
            if let since = typing.since {
                LabeledContent(SettingsWords.typingSince, value: since.formatted(date: .abbreviated, time: .shortened))
            }
            if let problem = typing.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.secondary)
            }
        } footer: {
            Text(SettingsWords.typingLimit)
        }
    }
}
