import AppKit
import SwiftUI

struct TypingState: Equatable, Sendable {
    /// Nil while the switch is off.
    var since: Date?
    var problem: String?
}

/// The right to type into every agent without a further unlock. The map server decides and keeps
/// it; the app only asks. The page cannot turn it on.
protocol TypingRight: Sendable {
    func state() async throws -> TypingState
    /// Asks the person for Touch ID or the Mac password, once.
    func turnOn() async throws -> TypingState
    func turnOff() async throws -> TypingState
}

/// A failure with a text for the person, in one line.
struct SettingsProblem: Error {
    let text: String
    let isCancelled: Bool

    init(_ text: String, isCancelled: Bool = false) {
        self.text = text
        self.isCancelled = isCancelled
    }
}

/// What the switch and the sign in the title bar show: only what the server has answered.
@MainActor
final class TypingSwitch: ObservableObject {
    @Published private(set) var since: Date?
    /// A question to the person or a change is open. Merely reading the state is neither.
    @Published private(set) var isBusy = false
    @Published private(set) var problem: String?
    private static let notAccepted = "It stays off: the map did not accept it."
    private let right: TypingRight
    private var changes = 0

    var isOn: Bool { since != nil }

    init(right: TypingRight) {
        self.right = right
    }

    func refresh() async {
        guard !isBusy else { return }
        let before = changes
        let state: TypingState
        do {
            state = try await right.state()
        } catch {
            let text = (error as? SettingsProblem)?.text ?? "The map does not answer, so this cannot be changed now."
            state = TypingState(since: since, problem: text)
        }
        guard before == changes else { return }  // A change since then knows better.
        (since, problem) = (state.since, state.problem)
    }

    func set(_ wanted: Bool) async {
        guard !isBusy, wanted != isOn else { return }
        let failure = wanted ? TypingSwitch.notAccepted
            : "It could not be turned off. Quit Wolfmux Map to end typing now, then turn it off here at the next start."
        await run(failure: failure) { [right] in try await wanted ? right.turnOn() : right.turnOff() }
    }

    enum Answer: Equatable { case wasOn, proven, cancelled, failed }

    /// On, by a press in the map. The server says first whether it still is: only then is there nothing to ask.
    /// While another question is open, here or in the settings, this one is refused and does not wait.
    func turnOnFromMap() async -> Answer {
        guard !isBusy else { return .failed }
        isBusy = true
        changes += 1
        defer { isBusy = false }
        do {
            let before = try await right.state()
            let state = before.since == nil ? try await right.turnOn() : before
            (since, problem) = (state.since, state.problem)
            if before.since != nil { return .wasOn }
            return state.since == nil ? .failed : .proven
        } catch {
            await tell(error, or: TypingSwitch.notAccepted)
            return (error as? SettingsProblem)?.isCancelled == true ? .cancelled : .failed
        }
    }

    private func run(failure: String, _ work: @escaping @Sendable () async throws -> TypingState) async {
        isBusy = true
        changes += 1
        defer { isBusy = false }
        do {
            let state = try await work()
            (since, problem) = (state.since, state.problem)
        } catch {
            await tell(error, or: failure)
        }
    }

    private func tell(_ error: Error, or failure: String) async {
        problem = (error as? SettingsProblem)?.text ?? failure
        // The refusal of an "off" can still have ended the right: ask what holds now.
        if let state = try? await right.state() { since = state.since }
    }
}

struct SettingsView: View {
    @ObservedObject var typing: TypingSwitch

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { typing.isOn }, set: { wanted in Task { await typing.set(wanted) } })) {
                    Text("Let me type into agents")
                    Text("Asks once for Touch ID or your Mac password. Then you can type on any agent's screen in this app, until you turn it off.")
                }
                .toggleStyle(.switch)
                .disabled(typing.isBusy)
                if let since = typing.since {
                    LabeledContent("On since", value: since.formatted(date: .abbreviated, time: .shortened))
                }
                if let problem = typing.problem {
                    Label(problem, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Agents")
            } footer: {
                Text("This does not protect against other programs that run under your account.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The app's settings: one window, made when it is first asked for. A new setting is a new
/// section in `SettingsView`.
@MainActor
final class SettingsWindow {
    let window: NSWindow
    private let typing: TypingSwitch

    init(typing: TypingSwitch) {
        self.typing = typing
        let content = NSHostingController(rootView: SettingsView(typing: typing))
        content.sizingOptions = .preferredContentSize  // The window grows with the line about a problem.
        window = NSWindow(contentViewController: content)
        window.styleMask = [.titled, .closable]
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        window.center()
    }

    func show() {
        Task { await typing.refresh() }
        window.makeKeyAndOrderFront(nil)
    }
}

/// "Typing on" in the title bar of the map, for as long as the switch is on. A click opens the settings.
@MainActor
final class TypingSign {
    let accessory = NSTitlebarAccessoryViewController()

    init(typing: TypingSwitch, open: @escaping () -> Void) {
        let sign = NSHostingView(rootView: TypingSignView(typing: typing, open: open))
        sign.frame.size = NSSize(width: 110, height: 28)
        accessory.view = sign
        accessory.layoutAttribute = .trailing
    }
}

struct TypingSignView: View {
    @ObservedObject var typing: TypingSwitch
    let open: () -> Void

    var body: some View {
        HStack {
            Spacer(minLength: 0)
            if typing.isOn {
                Button(action: open) {
                    Label("Typing on", systemImage: "keyboard").labelStyle(.titleAndIcon)
                }
                .buttonStyle(.borderless)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .help("You can type into agents without an unlock. Click to change it.")
            }
        }
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
