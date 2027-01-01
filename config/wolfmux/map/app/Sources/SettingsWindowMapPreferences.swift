import Combine
import Foundation

/// The app owns these two display preferences. They never go through teamctl.
@MainActor
final class SettingsMapPreferences {
    enum SceneCheck: String { case clear, unsentText, noAnswer }

    enum Option: String, CaseIterable {
        case scene = "map-scene"
        case detail = "map-detail"

        var choices: [String] {
            switch self {
            case .scene: ["archipelago", "islands"]
            case .detail: ["auto", "light", "full"]
            }
        }

        var defaultValue: String {
            switch self {
            case .scene: "archipelago"
            case .detail: "auto"
            }
        }

        func label(for value: String) -> String { value == "auto" ? "Automatic" : value.capitalized }

        fileprivate var key: String { "wolfmux-\(rawValue)" }
    }

    private(set) var values: [Option: String]
    private let changes = PassthroughSubject<Option, Never>()
    var updates: AnyPublisher<Option, Never> { changes.eraseToAnyPublisher() }
    /// The Map asks its page before changing the scene, since that loads a new page.
    var checkSceneChange: (@MainActor () async -> SceneCheck)?
    private let defaults: UserDefaults

    init(defaults: UserDefaults) {
        self.defaults = defaults
        values = Dictionary(uniqueKeysWithValues: Option.allCases.map { option in
            let saved = defaults.string(forKey: option.key)
            let value = saved.flatMap { option.choices.contains($0) ? $0 : nil } ?? option.defaultValue
            return (option, value)
        })
    }

    func value(for option: Option) -> String { values[option] ?? option.defaultValue }

    @discardableResult
    func set(_ option: Option, to value: String) -> Bool {
        guard option.choices.contains(value) else { return false }
        guard value != self.value(for: option) else { return true }
        if value == option.defaultValue { defaults.removeObject(forKey: option.key) }
        else { defaults.set(value, forKey: option.key) }
        values[option] = value
        changes.send(option)
        return true
    }

    static func option(for row: SettingsRow) -> Option? {
        guard row.place == .app, !row.isProtected else { return nil }
        return Option(rawValue: row.id)
    }
}
