import AppKit
import SwiftUI
import WebKit

// The settings window against made-up rows and a made-up writer. Nothing here runs teamctl, asks for a
// finger or shows a window.

private func expect(_ holds: Bool, _ what: String) {
    if !holds { fail(what) }
}

private let lighthouse = SettingsPlace.Project(root: "/made-up/lighthouse", name: "lighthouse")
private let observatory = SettingsPlace.Project(root: "/made-up/observatory", name: "observatory")
let harbor = SettingsPlace(project: lighthouse, team: "harbor")
private let madeUpKey = "made-up-key-4711"

/// Rows from the fixture, and what the made-up writer changed in them.
final class MadeUpSettings: SettingsSource, SettingsWriter, @unchecked Sendable {
    enum Behaviour { case ready, noSensor, touchFails, refuses, repeatsTheKey, readsBackOther, waits, longList, shortList, unclear, moves }

    private let lock = NSLock()
    private let fixture: [String: Any]
    private var changed: [String: SettingsReadBack] = [:]
    private var written: [(change: SettingsChange, hadTouch: Bool)] = []
    private var asked: [SettingsPlace] = []
    var behaviour = Behaviour.ready
    var isLocked = false
    var problem: String?

    init(_ file: String) {
        guard let data = FileManager.default.contents(atPath: file),
              let fixture = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { fail("no fixture") }
        self.fixture = fixture
    }

    var writes: [(change: SettingsChange, hadTouch: Bool)] { lock.withLock { written } }
    var readings: [SettingsPlace] { lock.withLock { asked } }

    var hasNoTeams = false
    func places() async throws -> [SettingsPlace] {
        if hasNoTeams { throw SettingsProblem("no teams now") }
        return [harbor, SettingsPlace(project: lighthouse, team: "signals"), SettingsPlace(project: observatory, team: "night")]
    }

    func list(for place: SettingsPlace) async throws -> SettingsList {
        lock.withLock { asked.append(place) }
        if let problem { throw SettingsProblem(problem) }
        var answer = fixture
        answer["team"] = place.team ?? NSNull()
        answer["project"] = place.project.map { ["root": $0.root, "name": $0.name] } ?? NSNull()
        answer["rows"] = lock.withLock {
            (fixture["rows"] as? [[String: Any]] ?? []).map { row in
                guard let now = changed[row["id"] as? String ?? ""] else { return row }
                return row.merging(["value": now.value, "source": now.source.rawValue]) { _, new in new }
            }
        }
        return try SettingsList.read(JSONSerialization.data(withJSONObject: answer), for: place)
    }

    /// Somebody else changes a value while the window shows the old one.
    func moves(_ id: String, to value: String) { lock.withLock { changed[id] = .init(value: value, source: .own) } }

    func canChange(_ row: SettingsRow) -> Bool { !isLocked }
    func canGoBack(_ row: SettingsRow) -> Bool { !isLocked }

    func write(_ change: SettingsChange, touch: SettingsTouch?, sending: @escaping @MainActor @Sendable () -> Void) async -> SettingsOutcome {
        lock.withLock { written.append((change, touch != nil)) }
        let row = (fixture["rows"] as? [[String: Any]] ?? []).first { $0["id"] as? String == change.id } ?? [:]
        if behaviour == .refuses { return .refused("Wolfmux refused it: a branch name needs {role} in it.") }
        if behaviour == .repeatsTheKey, case .key(let key) = change.value {
            return .refused("bad key " + key.withSecret { $0 })
        }
        if row["proof"] as? Bool == true, touch == nil {
            return .needsTouch(SettingsTouch(
                ticket: "made-up-ticket", from: lock.withLock { changed[change.id]?.value } ?? row["value"] as? String ?? "", to: SettingsWindowChecks.word(of: change),
                forWhom: "team harbor of lighthouse", loosens: "A worker can then change files outside its own folder.",
                command: "teamctl policy \(change.id) off --team harbor", hasSensor: behaviour != .noSensor,
                list: madeUpList(behaviour)))
        }
        if behaviour == .moves {  // Something else changed it while the person was looking.
            lock.withLock { changed[change.id] = .init(value: "moved", source: .own) }
            return .refused(SettingsWindowChecks.movedReason)
        }
        if touch != nil, behaviour == .touchFails { return .refused("The touch was not accepted.") }
        if touch != nil, behaviour == .waits {
            while !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            return .refused("You cancelled.")
        }
        if touch != nil { await sending() }
        if touch != nil, behaviour == .unclear {
            try? await Task.sleep(for: .milliseconds(100))
            return .unclear("Look at the value.")
        }
        let now: SettingsReadBack
        switch change.value {
        case .word(let word): now = .init(value: behaviour == .readsBackOther ? "something else" : word, source: .own)
        case .key: now = .init(value: "stored", source: .own)
        case .backToDefault: now = .init(value: row["default"] as? String ?? "", source: .default)
        }
        lock.withLock { changed[change.id] = now }
        return .saved(now)
    }
}

/// As teamctl writes the text of a preset.
private func madeUpList(_ behaviour: MadeUpSettings.Behaviour) -> String? {
    let count = behaviour == .longList ? 7 : behaviour == .shortList ? 1 : 0
    guard count > 0 else { return nil }
    return "Turn the delivery loop on\npreset delivery\n\nFor: team harbor\n" + (1...count).map {
        "\noption-\($0)\nBefore: not set (what counts now: off)\nAfter: on\nWhat this allows or changes: a made-up effect.\n"
    }.joined()
}

@MainActor
enum SettingsWindowChecks {
    nonisolated static func word(of change: SettingsChange) -> String {
        switch change.value {
        case .word(let word): word
        case .key: "a new key"
        case .backToDefault: "back to default"
        }
    }

    static func opened(_ fixture: String, _ behaviour: MadeUpSettings.Behaviour = .ready,
                               at place: SettingsPlace = harbor, github: GitHubRepositories = NoRepositories()) async -> (MadeUpSettings, SettingsStore) {
        let made = MadeUpSettings(fixture)
        made.behaviour = behaviour
        let store = SettingsStore(source: made, writer: made, github: github)
        await store.open()
        await store.choose(place)
        return (made, store)
    }

    static func row(_ id: String, in store: SettingsStore) -> SettingsRow {
        guard let row = store.rows.first(where: { $0.id == id }) else { fail("no row \(id)") }
        return row
    }

    // MARK: What it reads

    static func reading(_ fixture: String) async throws {
        let (made, store) = await opened(fixture)
        expect(store.phase == .ready && store.unreadable == 0 && store.rows.count == 27, "rows: \(store.rows.count) \(store.phase)")
        expect(made.readings.first == SettingsPlace(project: lighthouse), "the first view is not for all teams of the first project")
        let controls: [(String, SettingsRow.Control)] = [
            ("worker-isolation", .onOff(isOn: true)), ("WOLFMUX_METERED", .onOff(isOn: false)),
            ("worker-permissions", .choice(["skip", "lead", "ask"])), ("context-budget", .number),
            ("branch-template", .text), ("glm-key", .key(isStored: true)), ("kimi-key", .key(isStored: false)),
            ("claude", .shown), ("disk-min-gb", .shown), ("WOLFMUX_STORE", .shown), ("map-scene", .shown),
            (GitHubSettings.alerts, .onOff(isOn: false))]
        for (id, control) in controls { expect(row(id, in: store).control == control, "\(id): \(row(id, in: store).control)") }

        let sections = SettingsSection.allCases.flatMap { section in store.groups(of: section).flatMap(\.rows) }
        expect(Set(sections.map(\.id)) == Set(store.rows.map(\.id)).subtracting(["map-typing"]) && sections.count == 26,
               "a row stands nowhere, or twice")
        expect(store.groups(of: .advanced).flatMap(\.rows).map(\.id)
               == ["WOLFMUX_KIMI_CONTEXT", "WOLFMUX_APPROVAL_TIMEOUT", "WOLFMUX_HISTORY_DAYS"], "advanced")

        for (text, ids) in [("worker-isolation", ["worker-isolation"]), ("own FOLDER", ["worker-isolation"]),
                            ("history days", ["WOLFMUX_HISTORY_DAYS"]), ("no such thing", [])] {
            store.search = text
            expect(store.found.flatMap(\.rows).map(\.id) == ids, "search \(text): \(store.found.flatMap(\.rows).map(\.id))")
        }
        store.search = "type into"
        expect(store.isTypingFound, "the typing switch is not found")

        // A bad row, an unknown kind and a second row of one name spoil nothing else; a key never gets in.
        let good = ["id": "good", "section": 4, "name": "a\u{202e}b\nc", "help": "**x**", "where": "team", "proof": false, "slice": 1,
                    "advanced": false, "shown_only": false, "kind": "key", "value": madeUpKey, "source": "own", "default": "",
                    "takes_effect": "-", "command": NSNull()] as [String: Any]
        let answer: [String: Any] = ["version": 1, "team": NSNull(), "project": NSNull(), "rows": [
            good, good, ["id": "bad"], 7, good.merging(["id": "other", "kind": "dance"]) { _, new in new }]]
        let list = try SettingsList.read(JSONSerialization.data(withJSONObject: answer), for: .thisMac)
        expect(list.rows.map(\.id) == ["good"] && list.unreadable == 4, "bad rows: \(list)")
        expect(!"\(list)".contains(madeUpKey) && list.rows[0].error != nil, "a key came in with the list")
        expect(list.rows[0].name.plain == "a b c", "a name can hide or reorder text")

        for (change, text) in [(["version": 2], SettingsWords.listTooNew), (["team": "other"], SettingsWords.listOfAnother)] as [([String: Any], String)] {
            let data = try JSONSerialization.data(withJSONObject: answer.merging(change) { _, new in new })
            do {
                _ = try SettingsList.read(data, for: .thisMac)
                fail("accepted: \(text)")
            } catch { expect((error as? SettingsProblem)?.text == text, "\(error)") }
        }

        made.problem = "made-up trouble"
        await store.readAgain()
        expect(store.phase == .failed("made-up trouble") && store.rows.isEmpty, "old values stand after a failed reading")
        print("settings read")
    }

    // MARK: What it changes

    static func changing(_ fixture: String) async {
        var (made, store) = await opened(fixture)
        store.drafts["branch-template"] = "mine/{role}"
        store.saveDraft(of: row("branch-template", in: store))
        await store.settled()
        expect(row("branch-template", in: store).value == "mine/{role}" && store.notes["branch-template"] == .saved, "text not saved")
        expect(made.writes.count == 1 && made.writes[0].change.place == harbor, "for whom: \(made.writes)")
        store.goBack(row("branch-template", in: store))
        await store.settled()
        expect(row("branch-template", in: store).source == .default && !store.canGoBack(row("branch-template", in: store)), "not back")
        // What comes from all teams is not this team's own to take away; seen for all teams it is.
        expect(!store.canGoBack(row("review-gate", in: store)), "a value of all teams can be taken away from one")
        await store.choose(SettingsPlace(project: lighthouse))
        expect(store.canGoBack(row("review-gate", in: store)), "a value of all teams cannot be taken away")
        await store.choose(harbor)

        for wrong in ["", "x", "59999", "1e9", "999999999999999999999"] {
            store.drafts["context-budget"] = wrong
            store.saveDraft(of: row("context-budget", in: store))
            expect(store.working == nil && store.notes["context-budget"] == .problem("Type a whole number from 60000 to 99999999."), wrong)
        }
        expect(made.writes.count == 2, "a wrong number went out")
        store.drafts["context-budget"] = "70000"
        await store.choose(SettingsPlace(project: lighthouse))
        expect(store.drafts.isEmpty, "a typed value moved to another team")

        (made, store) = await opened(fixture, .refuses)
        store.change(row("layout", in: store), to: "main-vertical")
        await store.settled()
        expect(row("layout", in: store).value == "tiled", "a refused value is shown as set")
        expect(store.notes["layout"] == .problem("Wolfmux refused it: a branch name needs {role} in it."), "no reason")

        (made, store) = await opened(fixture, .readsBackOther)
        store.change(row("layout", in: store), to: "main-vertical")
        await store.settled()
        expect(row("layout", in: store).value == "something else"
               && store.notes["layout"] == .problem(SettingsWords.savedOtherwise("something else")), "the asked value stands for the real one")

        (made, store) = await opened(fixture)
        made.isLocked = true
        for one in store.rows {
            store.change(one, to: "x")
            store.goBack(one)
        }
        store.typedKeys["glm-key"] = madeUpKey
        store.saveKey(of: row("glm-key", in: store))
        await store.settled()
        expect(made.writes.isEmpty && store.typedKeys.isEmpty, "a locked row went out")
        expect(!LockedSettings().canChange(row("layout", in: store)), "the shipped writer changes something")
        print("settings changed")
    }

    // MARK: The finger

    nonisolated static let movedReason = "It has changed since it was shown. Choose the change again."

    /// A refusal can mean that the value moved: the window then shows the new one, and still says why.
    static func refusedBecauseItMoved(_ fixture: String) async {
        let (_, store) = await opened(fixture, .moves)
        store.change(row("layout", in: store), to: "main-vertical")
        await store.settled()
        expect(row("layout", in: store).value == "moved" && store.notes["layout"] == .problem(movedReason),
               "on the row: \(row("layout", in: store).value ?? "-") \(String(describing: store.notes["layout"]))")
        store.change(row("worker-permissions", in: store), to: "ask")
        await store.settled()
        store.useTouch()
        await store.settled()
        expect(row("worker-permissions", in: store).value == "moved" && store.asking?.failure == movedReason,
               "on the sheet: \(row("worker-permissions", in: store).value ?? "-") \(store.asking?.failure ?? "-")")
        print("settings read again after a refusal")
    }

    static func touching(_ fixture: String) async {
        var (made, store) = await opened(fixture)
        store.change(row("worker-isolation", in: store), to: "off")
        await store.settled()
        expect(store.asking?.touch.to == "off" && row("worker-isolation", in: store).value == "on", "changed before the touch")
        store.change(row("layout", in: store), to: "main-vertical")
        await store.choose(SettingsPlace(project: observatory))
        expect(store.place == harbor && made.writes.count == 1, "something else moved behind the question")
        store.useTouch()
        await store.settled()
        expect(store.asking == nil && row("worker-isolation", in: store).value == "off", "the touch did not save")
        expect(made.writes.map(\.hadTouch) == [false, true], "touches: \(made.writes.map(\.hadTouch))")
        store.useTouch()
        store.change(row("worker-isolation", in: store), to: "on")
        await store.settled()
        expect(made.writes.map(\.hadTouch) == [false, true, false], "one touch counted twice")
        store.cancelTouch()
        expect(store.asking == nil && row("worker-isolation", in: store).value == "off", "cancel changed something")

        (made, store) = await opened(fixture, .noSensor)
        store.change(row("worker-isolation", in: store), to: "off")
        await store.settled()
        store.useTouch()
        await store.settled()
        expect(made.writes.count == 1 && store.asking != nil, "went on without a sensor")

        (made, store) = await opened(fixture, .touchFails)
        store.change(row("worker-isolation", in: store), to: "off")
        await store.settled()
        for _ in 0..<2 {
            store.useTouch()
            await store.settled()
        }
        expect(store.asking?.failure == "The touch was not accepted." && made.writes.count == 2, "a failed touch can be tried on the same question")
        expect(row("worker-isolation", in: store).value == "on", "a failed touch changed something")

        for closes in [false, true] {
            (made, store) = await opened(fixture, .waits)
            store.change(row("worker-isolation", in: store), to: "off")
            await store.settled()
            store.useTouch()
            if closes { store.close() } else { store.cancelTouch() }
            await store.settled()
            expect(store.asking == nil && store.working == nil && store.notes.isEmpty, "a stopped prompt left something open")
        }
        print("settings touched")
    }

    // MARK: What only the real writer decides, and what a person hears

    static func deciding(_ fixture: String) async throws {
        guard let teamctl = SettingsTeamctl(command: .installed(home: "/nowhere")) else { fail("no teamctl") }
        let real = TouchSettings(teamctl: teamctl, source: MadeUpSettings(fixture))
        let (_, store) = await opened(fixture)
        for row in store.rows {
            let may = [.owner, .team, .project].contains(row.place) && row.kind != .key && row.id != "model"
            expect(real.canChange(row) == may, "\(row.id): may it be changed?")
            expect(real.canGoBack(row) == (may && row.place == .owner), "\(row.id): may it go back?")
        }
        expect(store.rows.contains { $0.kind == .key } && store.rows.contains { real.canGoBack($0) }
               && store.rows.contains { real.canChange($0) && !real.canGoBack($0) }, "the fixture shows too few kinds")
    }

    static func telling(_ fixture: String) async {
        for (how, heard) in [(.ready, SettingsWords.saved), (.touchFails, "The touch was not accepted."), (.unclear, "Look at the value.")]
            as [(MadeUpSettings.Behaviour, String)] {
            let (_, store) = await opened(fixture, how)
            var said: [String] = []
            store.announce = { said.append($0) }
            store.change(row("worker-isolation", in: store), to: "off")
            await store.settled()
            store.useTouch()
            await store.settled()
            expect(said == [heard] && !store.isSending, "VoiceOver hears \(said)")
        }
        // A change that was on its way when the window closed.
        var (made, store) = await opened(fixture, .unclear)
        store.change(row("worker-isolation", in: store), to: "off")
        await store.settled()
        store.useTouch()
        while !store.isSending { await Task.yield() }
        store.close()
        await store.settled()
        await store.open()
        expect(store.notes["worker-isolation"] == .problem("Look at the value."), "an unclear change is forgotten")

        (made, store) = await opened(fixture)
        made.hasNoTeams = true
        await store.open()
        expect(store.place == harbor && store.teamsProblem == "no teams now", "the place moved to \(store.place)")

        store.drafts["branch-template"] = row("branch-template", in: store).value
        store.saveDraft(of: row("branch-template", in: store))
        expect(store.drafts.isEmpty && made.writes.isEmpty, "the same value again leaves Save waiting")
        print("settings told")
    }

    // MARK: Keys

    static func keys(_ fixture: String) async {
        var (made, store) = await opened(fixture)
        guard let key = SettingsKey(typed: " \(madeUpKey)\n") else { fail("no key") }
        var dumped = ""
        dump(key, to: &dumped)
        dump(SettingsChange(id: "x", place: harbor, value: .key(key)), to: &dumped)
        expect(!(dumped + "\(key)" + String(reflecting: key) + "\(SettingsChange.Value.key(key))").contains("4711"), "a printed key: \(dumped)")
        expect("a\u{3164}b\u{202E}c".visible == "a\u{FFFD}b c" && String(repeating: "x", count: 2000).visible.count == 2000, "visible")
        expect(key.withSecret { $0 } == madeUpKey, "the key changed on its way")

        store.typedKeys["kimi-key"] = madeUpKey
        store.saveKey(of: row("kimi-key", in: store))
        expect(store.typedKeys.isEmpty, "the field keeps the key while it is sent")
        await store.settled()
        store.useTouch()
        await store.settled()
        expect(row("kimi-key", in: store).control == .key(isStored: true) && store.notes["kimi-key"] == .saved, "key not stored")
        expect(made.writes.count == 2, "writes")

        for leave in [{ $0.close() }, { $0.section = .models }, { $0.search = "x" }] as [(SettingsStore) -> Void] {
            (made, store) = await opened(fixture)
            store.typedKeys["kimi-key"] = madeUpKey
            leave(store)
            expect(store.typedKeys.isEmpty, "a typed key stays behind")
        }
        (made, store) = await opened(fixture, .repeatsTheKey)
        store.typedKeys["kimi-key"] = madeUpKey
        store.saveKey(of: row("kimi-key", in: store))
        await store.settled()
        expect(store.notes["kimi-key"] == .problem(SettingsWords.keyInAnswer) && row("kimi-key", in: store).value == "none", "an answer shows the key")
        print("settings keys kept")
    }
}

// MARK: The window itself

private struct TypingOff: TypingRight {
    func state() async throws -> TypingState { TypingState() }
    func turnOn() async throws -> TypingState { TypingState() }
    func turnOff() async throws -> TypingState { TypingState() }
}

@MainActor
extension SettingsWindowChecks {
    private struct Element {
        let role: NSAccessibility.Role
        let label: String
        let text: String
        let isOn: Bool?
    }

    private static let needLabels: Set<NSAccessibility.Role> = [.button, .checkBox, .popUpButton, .textField, .menuButton]

    /// Everything VoiceOver would meet, in its order. SwiftUI's own elements answer the questions without
    /// declaring the protocol, so they are asked by name.
    private static func elements(under one: Any, depth: Int = 0) -> [Element] {
        guard depth < 60, let one = one as? NSObject else { return [] }
        func said(_ name: String) -> Any? {
            one.responds(to: Selector(name)) ? one.perform(Selector(name))?.takeUnretainedValue() : nil
        }
        let label = ["accessibilityLabel", "accessibilityTitle"].compactMap { said($0) as? String }.first { !$0.isEmpty } ?? ""
        let isOn = one.responds(to: #selector(NSAccessibilityProtocol.isAccessibilityEnabled)) ? one.value(forKey: "accessibilityEnabled") as? Bool : nil
        let own = (said("accessibilityRole") as? String).map { [Element(role: NSAccessibility.Role(rawValue: $0), label: label, text: said("accessibilityValue") as? String ?? "", isOn: isOn)] } ?? []
        // The arrows of a scroll bar are the system's own.
        if own.first?.role == .scrollBar { return own }
        return own + (said("accessibilityChildren") as? [Any] ?? []).flatMap { elements(under: $0, depth: depth + 1) }
    }

    private static func draw(_ window: NSWindow, dark: Bool, to path: String) async throws {
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(250))
        expect(!window.isVisible, "a window is on a screen")
        try savePicture(of: window, to: path)
    }

    /// Every state of the design brief, light and dark, and the labels of every control in them.
    static func pictures(_ fixture: String, to folder: String) async throws {
        typealias Setup = @MainActor (SettingsStore) async -> Void
        let ask: Setup = { store in
            store.change(row("worker-isolation", in: store), to: "off")
            await store.settled()
        }
        let states: [(name: String, how: MadeUpSettings.Behaviour, small: Bool, setup: Setup)] = [
            ("a-providers", .ready, false, { _ in }),
            ("b-key-typed", .ready, false, { $0.typedKeys["kimi-key"] = madeUpKey }),
            ("b-key-refused", .repeatsTheKey, false, { store in
                store.typedKeys["kimi-key"] = madeUpKey
                store.saveKey(of: row("kimi-key", in: store))
                await store.settled()
            }),
            ("c-teams", .ready, false, { $0.section = .teams }),
            ("c-teams-small", .ready, true, { $0.section = .teams }),
            ("d-safety", .ready, false, { $0.section = .safety }),
            ("f-refused", .refuses, false, { store in
                store.section = .teams
                store.drafts["branch-template"] = "mine"
                store.saveDraft(of: row("branch-template", in: store))
                await store.settled()
            }),
            ("h-found", .ready, false, { $0.search = "worker" }),
            ("h-nothing", .ready, false, { $0.search = "submarine" }),
            ("l-github", .ready, false, GitHubChecks.show),
            ("l-github-small", .ready, true, GitHubChecks.show),
            ("i-advanced", .ready, false, { $0.section = .advanced }),
            ("j-fixed", .ready, false, { $0.section = .fixed })]
        for (name, how, small, setup) in states {
            try await picture(name, fixture, how, small: small, folder, setup)
        }
        try await picture("g-locked", fixture, .ready, locked: true, folder) { $0.section = .teams }
        try await picture("a-keys-shown-only", fixture, .ready, real: true, folder) { _ in }
        try await picture("k-memory", fixture, .ready, real: true, folder) { $0.search = "team-memory" }
        try await picture("k-layout-real", fixture, .ready, real: true, folder) { $0.search = "layout" }
        for (name, how) in [("e-touch", .ready), ("e-touch-failed", .touchFails), ("e-touch-no-sensor", .noSensor),
                            ("e-touch-list", .longList), ("e-touch-list-short", .shortList)]
            as [(String, MadeUpSettings.Behaviour)] {
            let (_, store) = await opened(fixture, how)
            await ask(store)
            if how == .touchFails {
                store.useTouch()
                await store.settled()
            }
            expect(store.asking != nil, "\(name): no question to draw")
            for dark in [false, true] {
                let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsTouchSheet(store: store)))
                window.isReleasedWhenClosed = false
                window.setContentSize(window.contentViewController?.view.fittingSize ?? .zero)
                try await draw(window, dark: dark, to: "\(folder)/\(name)-\(dark ? "dark" : "light").png")
                expectLabels(in: window, name)
            }
        }
        print("settings drawn")
    }

    /// The button of the finger stays off until the end of the changes was on screen.
    static func readingToTheEnd(_ fixture: String) async throws {
        typealias Move = @MainActor (NSTextView) -> Void
        let end: Move = { list in
            let key = "\u{F72B}"
            guard let press = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .function, timestamp: 0,
                                               windowNumber: list.window?.windowNumber ?? 0, context: nil, characters: key,
                                               charactersIgnoringModifiers: key, isARepeat: false, keyCode: 119) else { fail("no key press") }
            list.window?.sendEvent(press)
        }
        let voiceOver: Move = { list in
            let action = list.accessibilityCustomActions()?.first { $0.name == SettingsWords.toTheEnd }
            expect(action?.handler?() == true, "VoiceOver cannot go to the end")
        }
        let ways: [(name: String, how: MadeUpSettings.Behaviour, move: Move?)] = [
            ("short", .shortList, nil), ("mouse", .longList, { $0.scrollToEndOfDocument(nil) }), ("End key", .longList, end),
            ("VoiceOver", .longList, voiceOver)]
        for (name, how, move) in ways {
            let (made, store) = await opened(fixture, how)
            store.change(row("worker-isolation", in: store), to: "off")
            await store.settled()
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsTouchSheet(store: store)))
            window.isReleasedWhenClosed = false
            window.setContentSize(window.contentViewController?.view.fittingSize ?? .zero)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(400))
            guard let list = window.contentView.flatMap(textView(in:)) else { fail("\(name): no list of changes") }
            expect(window.firstResponder === list, "\(name): the keyboard is not in the list")
            if let move {
                expect(touchButtonIsOn(in: window) == false, "\(name): the finger is offered before the end was seen")
                store.useTouch()
                await store.settled()
                expect(made.writes.count == 1, "\(name): went on before the end was seen")
                list.pageDown(nil)
                try await Task.sleep(for: .milliseconds(300))
                expect(touchButtonIsOn(in: window) == false, "\(name): one page down counts as the end: \(list.visibleRect) of \(list.frame), text \(list.layoutManager?.usedRect(for: list.textContainer!) ?? .zero)")
                move(list)
                try await Task.sleep(for: .milliseconds(400))
            }
            expect(touchButtonIsOn(in: window) == true, "\(name): the end was seen, but the finger is not offered")
            store.useTouch()
            await store.settled()
            expect(made.writes.map(\.hadTouch) == [false, true], "\(name): the touch was not sent")
        }
        let (_, store) = await opened(fixture, .longList)
        store.change(row("worker-isolation", in: store), to: "off")
        await store.settled()
        store.sawTheEnd(of: UUID())
        expect(store.asking?.isRead == false, "the end of another question counts for this one")
        print("settings changes read to the end")
    }

    private static func textView(in view: NSView) -> NSTextView? {
        (view as? NSTextView) ?? view.subviews.lazy.compactMap { textView(in: $0) }.first
    }

    private static func touchButtonIsOn(in window: NSWindow) -> Bool? {
        window.contentView.flatMap { elements(under: $0) }?.first { $0.label == SettingsWords.useTouch }?.isOn
    }

    private static func picture(_ name: String, _ fixture: String, _ how: MadeUpSettings.Behaviour, small: Bool = false,
                                locked: Bool = false, real: Bool = false, _ folder: String, _ setup: @MainActor (SettingsStore) async -> Void) async throws {
        let made = MadeUpSettings(fixture)
        (made.behaviour, made.isLocked) = (how, locked)
        guard let teamctl = SettingsTeamctl(command: .installed(home: "/nowhere")) else { fail("no teamctl") }
        let writer: any SettingsWriter = real ? TouchSettings(teamctl: teamctl, source: made) : made
        let settings = SettingsWindow(typing: TypingSwitch(right: TypingOff()), source: made, writer: writer, github: MadeUpRepositories())
        await settings.store.open()
        await settings.store.choose(harbor)
        await setup(settings.store)
        if small { settings.window.setContentSize(SettingsLayout.smallest) }
        for dark in [false, true] {
            try await draw(settings.window, dark: dark, to: "\(folder)/\(name)-\(dark ? "dark" : "light").png")
        }
        // Tall enough for every row: a list makes only what can be seen.
        settings.window.setContentSize(NSSize(width: SettingsLayout.window.width, height: 3000))
        settings.window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(200))
        expectLabels(in: settings.window, name)
        if real { expectShipped(in: settings.window, name) }
        settings.window.close()
        expect(settings.store.typedKeys.isEmpty, "closing the window keeps a typed key")
    }

    /// The shipped writer cannot change a key: its row says whether one is stored, and offers no field and no button.
    /// A row that asks for a touch says so of this window only.
    private static func expectShipped(in window: NSWindow, _ name: String) {
        let labels = (window.contentView.map { elements(under: $0) } ?? []).flatMap { [$0.label, $0.text] }
        if name.hasPrefix("k-") {
            expect(labels.contains { $0.contains(SettingsWords.needsTouch) }, "\(name): \(labels)")
            expect(!labels.contains { $0.contains("Needs Touch") || $0.contains("only") }, "\(name): \(labels)")
            expect(!labels.contains { $0.contains(SettingsWords.copy) }, "\(name): names a command")
            return
        }
        for word in [SettingsWords.saveKey, SettingsWords.replaceKey, SettingsWords.removeKey, SettingsWords.newKey] {
            expect(!labels.contains { $0.contains(word) }, "\(name): offers \(word)")
        }
        for word in [SettingsWords.keyStored, SettingsWords.noKey] {
            expect(labels.contains { $0.contains(word) }, "\(name): does not say \(word): \(labels)")
        }
    }

    private static func expectLabels(in window: NSWindow, _ name: String) {
        let all = window.contentView.map { elements(under: $0) } ?? []
        let controls = all.filter { needLabels.contains($0.role) }
        expect(!controls.isEmpty, "\(name): VoiceOver finds no control among \(all)")
        expect(controls.allSatisfy { !$0.label.isEmpty }, "\(name): a control without a label: \(controls)")
        expect(Set(controls.map(\.label)).count == controls.count, "\(name): two controls with one label: \(controls)")
        expect(!controls.contains { label in
            let halves = label.label.components(separatedBy: ", ")
            return Set(halves).count < halves.count
        }, "\(name): a label is read twice: \(controls)")
        expect(!all.contains { ($0.label + $0.text).contains("4711") }, "\(name): VoiceOver reads the key")
        // Tab takes the same order, but only in a window on a screen, so this is as near as a check comes.
        let branches = "Names of new branches"
        expect(name != "c-teams" || controls.map(\.label) == [
            SettingsWords.picker, SettingsWords.search, "Finished work waits for review", "No open task at the end of a turn", branches,
            SettingsWords.of(SettingsWords.save, branches), SettingsWords.of(SettingsWords.backToDefault, branches)
        ], "\(name): the order of the controls: \(controls.map(\.label))")
        print("labels \(name): \(controls.map(\.label).joined(separator: " | "))")
    }

    // MARK: The page

    /// The app as it starts, with a page that tries every way it has to open, read or drive the settings.
    static func pageStaysOut() async throws {
        var shown: MapWindow?
        let app = AppDelegate(command: .madeUp(resources: URL(fileURLWithPath: arguments[4])), show: { shown = $0 }, refuse: { fail($0.text) })
        app.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))
        guard let map = shown else { fail("no map") }
        drawWithoutScreen(map.webView)
        let deadline = Date() + 20
        while (try? await map.webView.evaluateJavaScript("document.readyState === 'complete' && location.protocol === 'wolfmux-map:'")) as? Bool != true {
            if Date() > deadline { fail("the page did not load") }
            try await Task.sleep(for: .milliseconds(200))
        }
        let said = try await map.webView.callAsyncJavaScript("""
        const out = { opened: false };
        const token = (await (await fetch('/api/session')).json()).token;
        const headers = { 'Content-Type': 'application/json', 'X-Wolfmux-Map-Token': token };
        out.routes = [];
        for (const path of ['/api/setting', '/api/settings', '/setting', '/settings', '/typing']) {
          for (const how of [{}, { method: 'POST', body: '{}' }]) {
            try { out.routes.push((await fetch(path, { ...how, headers })).status); } catch { out.routes.push('blocked'); }
          }
        }
        // The names of the page's own handlers cannot be listed, so the likely ones are called.
        out.handlers = ['settings', 'setting', 'openSettings', 'showSettings', 'SettingsWriter', 'write']
          .filter((name) => window.webkit?.messageHandlers?.[name]);
        out.typing = await window.webkit.messageHandlers.askTyping.postMessage('settings');
        for (const address of ['wolfmux-map://settings/', 'x-apple.systempreferences:', 'wolfmux-settings://open']) {
          out.opened = Boolean(window.open(address)) || out.opened;
          const link = document.createElement('a');
          link.href = address;
          document.body.append(link);
          link.click();
        }
        for (const target of [window, document.body]) {
          target.dispatchEvent(new KeyboardEvent('keydown', { key: ',', code: 'Comma', metaKey: true, bubbles: true }));
        }
        await new Promise((done) => setTimeout(done, 500));
        out.address = location.href;
        return JSON.stringify(out);
        """, contentWorld: .page) as? String ?? "none"
        expect(app.settings == nil, "the page opened the settings")
        guard let out = try JSONSerialization.jsonObject(with: Data(said.utf8)) as? [String: Any] else { fail(said) }
        let routes = out["routes"] as? [Any] ?? []
        expect(routes.count == 10 && routes.allSatisfy { ($0 as? Int).map { $0 >= 400 } ?? true }, "a route answers: \(said)")
        expect((out["handlers"] as? [Any])?.isEmpty == true && out["typing"] as? String == "failed"
               && out["opened"] as? Bool == false && out["address"] as? String == "wolfmux-map://app/", said)
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        print("the page stays out of the settings")
    }

    ///   map-check --settings <settings.json> <folder for pictures> <resources> [logic|pictures|page]
    /// The parts need nothing from each other, so they can run at the same time.
    static func run() async throws -> Never {
        let part = arguments.count > 5 ? arguments[5] : nil
        expect(part.map(["logic", "pictures", "page"].contains) ?? true, "no such part")
        // SwiftUI builds what VoiceOver reads only once somebody has asked for it, and there is no newer way to ask.
        NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true as NSNumber, with: "AXEnhancedUserInterface")
        if part ?? "logic" == "logic" {
            try await reading(arguments[2])
            await changing(arguments[2])
            await touching(arguments[2])
            await refusedBecauseItMoved(arguments[2])
            await keys(arguments[2])
            try await GitHubChecks.run(arguments[2])
            try await deciding(arguments[2])
            await telling(arguments[2])
            try await readingToTheEnd(arguments[2])
        }
        if part ?? "pictures" == "pictures" { try await pictures(arguments[2], to: arguments[3]) }
        if part ?? "page" == "page" { try await pageStaysOut() }
        expect(!NSApp.isActive, "the checks came to the front")
        exit(0)
    }
}
