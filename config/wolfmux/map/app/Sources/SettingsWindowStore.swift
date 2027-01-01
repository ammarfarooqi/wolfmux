import Accessibility
import Combine
import SwiftUI

/// What the settings window shows and does, without any view.
@MainActor
final class SettingsStore: ObservableObject {
    enum Phase: Equatable { case loading, ready, failed(String) }

    enum Note: Equatable {
        case saved
        case keySaved(Date)
        case problem(String)

        var text: String {
            switch self {
            case .saved: SettingsWords.saved
            case .keySaved(let date): "Saved \(date.formatted(date: .abbreviated, time: .shortened))"
            case .problem(let text): text
            }
        }
        var isSaved: Bool {
            switch self {
            case .saved, .keySaved: true
            case .problem: false
            }
        }
    }

    /// An open question about a protected change.
    struct Asking: Identifiable {
        let id = UUID()
        let row: SettingsRow
        let change: SettingsChange
        let touch: SettingsTouch
        /// Why the touch did not do it. Then only the terminal is left.
        var failure: String?
        /// Of the list of changes, if there is one.
        var sawTheEnd = false

        var isRead: Bool { touch.list == nil || sawTheEnd }
    }

    @Published private(set) var phase = Phase.loading
    @Published private(set) var teams: [SettingsPlace] = []
    @Published private(set) var teamsProblem: String?
    @Published private(set) var place = SettingsPlace.thisMac
    @Published private(set) var rows: [SettingsRow] = []
    @Published private(set) var unreadable = 0
    @Published private(set) var notes: [String: Note] = [:]
    /// The row whose change is on its way. One at a time.
    @Published private(set) var working: String?
    /// It is past the finger: nothing stops it any more.
    @Published private(set) var isSending = false
    @Published private(set) var asking: Asking?
    @Published private(set) var pendingScene: String?
    @Published var section = SettingsSection.providers { didSet { if section != oldValue { forgetKeys() } } }
    @Published var search = "" { didSet { if search != oldValue { forgetKeys() } } }
    @Published var drafts: [String: String] = [:]
    @Published var typedKeys: [String: String] = [:]
    /// The repositories and account information from the Map snapshot.
    @Published private(set) var repositories: [GitHubRepository] = []
    /// Logins typed and not saved yet, by repository.
    @Published var loginDrafts: [String: String] = [:]
    @Published var newLogin = NewLogin()

    private let source: SettingsSource
    private let writer: SettingsWriter
    private let github: GitHubRepositories
    private let mapPreferences: SettingsMapPreferences?
    private var mapPreferenceUpdates: AnyCancellable?
    private var isOpen = false
    private var reading = 0
    private var readingTeams = 0
    private var readingRepositories = false
    /// For VoiceOver: what a change led to appears far from the control. Made up in the checks.
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    private var sending: Task<Void, Never>?
    private var pendingKey: SettingsKey?
    private var keyExpiry: Task<Void, Never>?

    init(source: SettingsSource, writer: SettingsWriter, github: GitHubRepositories = NoRepositories(),
         mapPreferences: SettingsMapPreferences? = nil) {
        self.source = source
        self.github = github
        self.writer = writer
        self.mapPreferences = mapPreferences
        mapPreferenceUpdates = mapPreferences?.updates.sink { [weak self] _ in
            guard let self, let mapPreferences = self.mapPreferences else { return }
            rows = rows.map { Self.readingMapPreference($0, values: mapPreferences.values) }
        }
    }

    var isBusy: Bool { working != nil || asking != nil }

    // MARK: Reading

    func open() async {
        isOpen = true
        await readTeams()
        await read()
        await readRepositories()
    }

    func readRepositories() async {
        guard isOpen, !readingRepositories else { return }
        readingRepositories = true
        defer { readingRepositories = false }
        let updated = await github.known()
        if isOpen, !Task.isCancelled, repositories != updated { repositories = updated }
    }

    func watchRepositories() async {
        while isOpen, !Task.isCancelled {
            await readRepositories()
            try? await Task.sleep(for: .seconds(5))
        }
    }

    /// Nothing typed outlives the window, and no question stays open behind it.
    func close() {
        isOpen = false
        forgetTyped()
        notes = [:]
        search = ""
        if working == nil { asking = nil } else { sending?.cancel() }
    }

    func choose(_ wanted: SettingsPlace) async {
        guard !isBusy, wanted != place else { return }
        place = wanted
        forgetTyped()
        notes = [:]
        rows = []  // No value of one team may stand under the name of another, not even for a moment.
        await read()
    }

    func readAgain() async {
        await readTeams()
        await read()
        await readRepositories()
    }

    private func readTeams() async {
        readingTeams += 1
        let mine = readingTeams
        do {
            let places = try await source.places()
            guard mine == readingTeams else { return }
            (teams, teamsProblem) = (places, nil)
        } catch {
            guard mine == readingTeams else { return }
            // The teams of before stay: the place must not become a wider one behind the person's back.
            teamsProblem = SettingsStore.text(of: error, or: SettingsWords.teamsUnreadable)
        }
        guard !isBusy, !choices.contains(place) else { return }
        place = choices.first ?? .thisMac
        rows = []
        forgetTyped()
        notes = [:]
    }

    /// The projects in order, each with all its teams first; or only this Mac.
    var projects: [(project: SettingsPlace.Project, places: [SettingsPlace])] {
        var order: [SettingsPlace.Project] = []
        for team in teams { if let project = team.project, !order.contains(project) { order.append(project) } }
        return order.map { project in
            (project, [SettingsPlace(project: project)] + teams.filter { $0.project == project })
        }
    }

    private var choices: [SettingsPlace] {
        let all = projects.flatMap(\.places)
        return all.isEmpty ? [.thisMac] : all
    }

    private func read() async {
        reading += 1
        let (mine, asked) = (reading, place)
        if rows.isEmpty { phase = .loading }
        do {
            let list = try await source.list(for: asked)
            guard mine == reading else { return }  // A later reading knows better.
            let shown = list.rows.map { Self.readingMapPreference($0, values: mapPreferences?.values ?? [:]) }
            (rows, unreadable, phase) = (shown, list.unreadable, .ready)
            let storedKeys = Set(shown.filter { $0.control == .key(isStored: true) }.map(\.id))
            for (id, note) in notes where !storedKeys.contains(id) {
                if case .keySaved = note { notes[id] = nil }
            }
        } catch {
            guard mine == reading else { return }
            (rows, unreadable) = ([], 0)
            phase = .failed(SettingsStore.text(of: error, or: SettingsWords.listUnreadable))
        }
    }

    private static func readingMapPreference(_ row: SettingsRow, values: [SettingsMapPreferences.Option: String]) -> SettingsRow {
        guard let option = SettingsMapPreferences.option(for: row), let value = values[option] else { return row }
        return row.reading(.init(value: value, source: value == option.defaultValue ? .default : .own))
    }

    private static func text(of error: Error, or other: String) -> String {
        (error as? SettingsProblem)?.text ?? other
    }

    // MARK: Showing

    /// The rows of the pane, in groups. Section 9 and every row marked advanced stand under Advanced only.
    func groups(of section: SettingsSection) -> [(section: SettingsSection, rows: [SettingsRow])] {
        let shown = rows.filter { row in
            guard !isTyping(row) else { return false }
            return section == .advanced ? row.isAdvanced || row.section == .advanced : row.section == section && !row.isAdvanced
        }
        return grouped(shown)
    }

    /// Every word must be in the plain name, the real name, the help or the section's name.
    var found: [(section: SettingsSection, rows: [SettingsRow])] {
        grouped(rows.filter { row in
            !isTyping(row) && matches([row.name, row.id, row.help, SettingsWords.title(of: row.section)])
        })
    }

    var isSearching: Bool { !words.isEmpty }
    var isTypingFound: Bool {
        matches([SettingsWords.typingName, SettingsWords.typingHelp, SettingsWords.title(of: .safety)] + typingRows.map(\.id))
    }

    /// The typing switch keeps its own state in the map server; the list only names it.
    private func isTyping(_ row: SettingsRow) -> Bool { row.place == .app && row.section == .safety }
    private var typingRows: [SettingsRow] { rows.filter(isTyping) }
    private var words: [Substring] { search.split(whereSeparator: \.isWhitespace) }

    private func matches(_ texts: [String]) -> Bool {
        let all = texts.joined(separator: "\n")
        return words.allSatisfy { all.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private func grouped(_ shown: [SettingsRow]) -> [(section: SettingsSection, rows: [SettingsRow])] {
        SettingsSection.allCases.compactMap { section in
            let its = shown.filter { $0.section == section }
            return its.isEmpty ? nil : (section, its)
        }
    }

    func canChange(_ row: SettingsRow) -> Bool {
        guard row.control != .shown else { return false }
        if row.place == .app { return mapPreferences != nil && SettingsMapPreferences.option(for: row) != nil }
        return writer.canChange(row)
    }

    func canGoBack(_ row: SettingsRow) -> Bool {
        guard canChange(row), row.kind != .key,
              SettingsMapPreferences.option(for: row) != nil || writer.canGoBack(row) else { return false }
        return row.isOwn(at: place)
    }

    // MARK: Changing

    func draft(of row: SettingsRow) -> String { drafts[row.id] ?? row.value ?? "" }

    func change(_ row: SettingsRow, to word: String) {
        guard word != row.value else {
            drafts[row.id] = nil
            return
        }
        send(row, .word(word))
    }

    func changeModel(_ row: SettingsRow, _ edit: AgentModelChange) {
        guard case .agentModels(let agents) = row.control, agents.contains(where: { $0.role == edit.role }) else { return }
        send(row, .model(edit))
    }

    func modelOptions(for role: String) async throws -> AgentModelOptions {
        try await source.modelOptions(for: role, at: place)
    }

    func saveDraft(of row: SettingsRow) {
        guard let typed = drafts[row.id] else { return }
        // Wolfmux knows no empty list of logins, only none.
        if row.id == GitHubSettings.logins, typed.allSatisfy(\.isWhitespace) { return goBack(row) }
        guard row.kind == .int else { return change(row, to: typed) }
        guard let number = Int(typed.trimmingCharacters(in: .whitespaces)),
              number >= row.min ?? .min, number <= row.max ?? .max else {
            tell(row, .problem(SettingsWords.notANumber(min: row.min, max: row.max)))
            return
        }
        change(row, to: String(number))
    }

    /// The field is empty again before the key leaves, whatever becomes of it.
    func saveKey(of row: SettingsRow) {
        let typed = typedKeys.removeValue(forKey: row.id)
        guard let typed, case .key(let isStored) = row.control else { return }
        guard let key = SettingsKey(typed: typed) else { return tell(row, .problem(SettingsWords.invalidKey)) }
        send(row, .key(key, replacing: isStored))
    }

    func startTypingKey(in row: SettingsRow) {
        typedKeys = typedKeys.filter { $0.key == row.id }
    }

    func goBack(_ row: SettingsRow) {
        if row.kind == .key { forgetKeys() }
        send(row, .backToDefault)
    }

    func changeSceneAnyway(_ row: SettingsRow) {
        guard isOpen, !isBusy, canChange(row), SettingsMapPreferences.option(for: row) == .scene,
              let mapPreferences, let pendingScene else { return }
        self.pendingScene = nil
        mapPreferences.set(.scene, to: pendingScene)
        tell(row, .saved)
    }

    private func send(_ row: SettingsRow, _ value: SettingsChange.Value) {
        guard isOpen, !isBusy, canChange(row) else { return }
        if let option = SettingsMapPreferences.option(for: row), let mapPreferences {
            let desired: String
            switch value {
            case .word(let word): desired = word
            case .backToDefault: desired = option.defaultValue
            default: return
            }
            if option == .scene { pendingScene = nil }
            guard option.choices.contains(desired) else { return tell(row, .problem(SettingsWords.cannotBeSet)) }
            if option == .scene, desired != mapPreferences.value(for: .scene), let checkScene = mapPreferences.checkSceneChange {
                working = row.id
                sending = Task {
                    let check = await checkScene()
                    working = nil
                    guard isOpen, !Task.isCancelled else { return }
                    switch check {
                    case .clear:
                        mapPreferences.set(option, to: desired)
                        tell(row, .saved)
                    case .unsentText:
                        pendingScene = desired
                        tell(row, .problem("You have unsent text on the Map. Send or clear it, then choose again."))
                    case .noAnswer:
                        tell(row, .problem("The Map does not answer. Try again in a moment."))
                    }
                }
            } else {
                mapPreferences.set(option, to: desired)
                tell(row, .saved)
            }
            return
        }
        notes[row.id] = nil
        run(SettingsChange(id: row.id, place: reach(of: row), value: value), on: row, touch: nil)
    }

    func tell(_ row: SettingsRow, _ note: Note) {
        notes[row.id] = note
        if isOpen { announce(note.text.plain) }
    }

    private func reach(of row: SettingsRow) -> SettingsPlace {
        switch row.place {
        case .team: place
        case .project: SettingsPlace(project: place.project)
        case .owner, .keychain, .login, .app, .none: .thisMac
        }
    }

    /// The person has read the question and wants to go on.
    func useTouch() {
        guard let asking, working == nil, asking.failure == nil, asking.touch.canConfirm, asking.isRead else { return }
        run(asking.change, on: asking.row, touch: asking.touch)
    }

    /// The end of the list of changes was on screen. An older question does not count for this one.
    func sawTheEnd(of question: UUID) {
        if asking?.id == question { asking?.sawTheEnd = true }
    }

    /// While the finger is awaited this only asks the writer to stop: what it then says still counts.
    func cancelTouch() {
        discardPendingKey()
        if working == nil { asking = nil } else if !isSending { sending?.cancel() }
    }

    private func run(_ change: SettingsChange, on row: SettingsRow, touch: SettingsTouch?) {
        working = row.id
        if touch == nil, let key = change.key {
            typedKeys = [:]
            pendingKey = key
            expire(key, on: row, at: key.expires)
        }
        sending = Task {
            let outcome = await writer.write(change, touch: touch) { [weak self] in self?.isSending = true }
            await finish(SettingsStore.withoutKey(outcome, of: change), change, on: row)
        }
    }

    /// Waits until a change has come to its end or to a question. For the checks.
    func settled() async { await sending?.value }

    private func finish(_ outcome: SettingsOutcome, _ change: SettingsChange, on row: SettingsRow) async {
        let wasStopped = Task.isCancelled
        (working, isSending) = (nil, false)
        if case .needsTouch(let touch) = outcome, let key = change.key, key === pendingKey,
           isOpen, !wasStopped, touch.canConfirm {
            expire(key, on: row, at: min(key.expires, touch.keyDeadline ?? key.expires))
        } else if change.key != nil {
            discardPendingKey()
        }
        switch outcome {
        case .saved(let now):
            asking = nil
            drafts[row.id] = nil
            if row.id == GitHubSettings.logins { forgetLogins(savedIn: now.value) }
            rows = rows.map { $0.id == row.id ? $0.reading(now) : $0 }
            if case .model(let edit) = change.value,
               AgentModel.read(now.value).first(where: { $0.role == edit.role })?.model != edit.model {
                tell(row, .problem(SettingsWords.changedUnread))
            } else if case .word(let wanted) = change.value, wanted != now.value {
                tell(row, .problem(SettingsWords.savedOtherwise(now.value)))
            } else if change.key != nil {
                if isOpen, !wasStopped, now.value == SettingsRow.keyWords.stored { tell(row, .keySaved(Date())) }
            } else {
                tell(row, .saved)
            }
            if isOpen { await read() }  // One option can move another.
        case .refused(let why):
            if asking != nil, !wasStopped, isOpen {
                asking?.failure = why
                announce(why.plain)
            } else {
                asking = nil
                if isOpen, !wasStopped { tell(row, .problem(why)) }
            }
            if isOpen { await read() }  // It may have been refused because the value had moved.
        case .unclear(let what):
            asking = nil
            tell(row, .problem(what))  // Also in a closed window: it stands there when it opens again.
            if isOpen { await read() }
        case .needsTouch(let touch) where isMoved(touch, row):
            asking = nil
            if isOpen, !wasStopped { tell(row, .problem(SettingsWords.loginsMoved)) }
            if isOpen { await read() }
        case .needsTouch(let touch):
            asking = isOpen && !wasStopped ? Asking(row: row, change: change, touch: touch) : nil
        }
    }

    /// An answer that repeats the key is not shown.
    private static func withoutKey(_ outcome: SettingsOutcome, of change: SettingsChange) -> SettingsOutcome {
        guard let key = change.key else { return outcome }
        switch outcome {
        case .saved(let now):
            let isState = [SettingsRow.keyWords.stored, SettingsRow.keyWords.none].contains(now.value)
            return isState ? outcome : .refused(SettingsWords.keyStateUnknown)
        case .refused(let why), .unclear(let why):
            return key.isIn(why) ? .refused(SettingsWords.keyInAnswer) : outcome
        case .needsTouch(let touch):
            let texts = [touch.from, touch.to, touch.forWhom, touch.loosens ?? "", touch.command ?? "", touch.list ?? ""]
            return texts.contains(where: key.isIn) ? .refused(SettingsWords.keyInAnswer) : outcome
        }
    }

    private func expire(_ key: SettingsKey, on row: SettingsRow, at deadline: Date) {
        keyExpiry?.cancel()
        keyExpiry = Task { [weak self, weak key] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
            catch { return }
            guard let self, let key, key === pendingKey else { return }
            discardPendingKey()
            if !isSending {
                cancelTouch()
                asking = nil
                tell(row, .problem(SettingsWords.questionTooOld))
            }
        }
    }

    private func discardPendingKey() {
        pendingKey?.discard()
        pendingKey = nil
        keyExpiry?.cancel()
        keyExpiry = nil
    }

    private func forgetKeys() {
        typedKeys = [:]
        if pendingKey != nil {
            cancelTouch()
            asking = nil
        }
    }

    private func forgetTyped() {
        drafts = [:]
        pendingScene = nil
        (loginDrafts, newLogin) = ([:], NewLogin())
        forgetKeys()
    }
}
