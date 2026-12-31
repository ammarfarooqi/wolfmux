import Accessibility
import SwiftUI

/// What the settings window shows and does, without any view. Values come only from `source`, or from
/// what `writer` read back.
@MainActor
final class SettingsStore: ObservableObject {
    enum Phase: Equatable { case loading, ready, failed(String) }

    enum Note: Equatable {
        case saved
        case problem(String)

        var text: String {
            switch self {
            case .saved: SettingsWords.saved
            case .problem(let text): text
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
    private var isOpen = false
    private var reading = 0
    private var readingTeams = 0
    private var readingRepositories = false
    /// For VoiceOver: what a change led to appears far from the control. Made up in the checks.
    var announce: (String) -> Void = { AccessibilityNotification.Announcement($0).post() }
    private var sending: Task<Void, Never>?

    init(source: SettingsSource, writer: SettingsWriter, github: GitHubRepositories = NoRepositories()) {
        self.source = source
        self.github = github
        self.writer = writer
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
            (rows, unreadable, phase) = (list.rows, list.unreadable, .ready)
        } catch {
            guard mine == reading else { return }
            (rows, unreadable) = ([], 0)
            phase = .failed(SettingsStore.text(of: error, or: SettingsWords.listUnreadable))
        }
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

    func canChange(_ row: SettingsRow) -> Bool { row.control != .shown && writer.canChange(row) }

    func canGoBack(_ row: SettingsRow) -> Bool {
        guard canChange(row), row.kind != .key, writer.canGoBack(row) else { return false }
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
        guard let key = typed.flatMap(SettingsKey.init(typed:)) else { return }
        send(row, .key(key))
    }

    func goBack(_ row: SettingsRow) { send(row, .backToDefault) }

    private func send(_ row: SettingsRow, _ value: SettingsChange.Value) {
        guard isOpen, !isBusy, canChange(row) else { return }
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
        guard let asking, working == nil, asking.failure == nil, asking.touch.hasSensor, asking.isRead else { return }
        run(asking.change, on: asking.row, touch: asking.touch)
    }

    /// The end of the list of changes was on screen. An older question does not count for this one.
    func sawTheEnd(of question: UUID) {
        if asking?.id == question { asking?.sawTheEnd = true }
    }

    /// While the finger is awaited this only asks the writer to stop: what it then says still counts.
    func cancelTouch() {
        if working == nil { asking = nil } else { sending?.cancel() }
    }

    private func run(_ change: SettingsChange, on row: SettingsRow, touch: SettingsTouch?) {
        working = row.id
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
        switch outcome {
        case .saved(let now):
            asking = nil
            drafts[row.id] = nil
            if row.id == GitHubSettings.logins { forgetLogins(savedIn: now.value) }
            rows = rows.map { $0.id == row.id ? $0.reading(now) : $0 }
            if case .word(let wanted) = change.value, wanted != now.value {
                tell(row, .problem(SettingsWords.savedOtherwise(now.value)))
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
        guard case .key(let key) = change.value else { return outcome }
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

    private func forgetKeys() { typedKeys = [:] }

    private func forgetTyped() {
        drafts = [:]
        (loginDrafts, newLogin) = ([:], NewLogin())
        forgetKeys()
    }
}
