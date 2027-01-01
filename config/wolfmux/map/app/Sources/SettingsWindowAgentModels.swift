import SwiftUI

struct AgentModel: Equatable, Identifiable {
    static let rowID = "model"
    let role: String
    let model: String
    var id: String { role }

    static func knownRole(_ role: String) -> Bool {
        role.range(of: "\\A[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?\\z", options: .regularExpression) != nil
    }

    /// The list command sends one role and its recorded model per line.
    static func read(_ value: String) -> [AgentModel] {
        value.split(separator: "\n").compactMap { line in
            guard let separator = line.range(of: ": ") else { return nil }
            let role = String(line[..<separator.lowerBound])
            let model = String(line[separator.upperBound...])
            guard knownRole(role), !model.isEmpty else { return nil }
            return AgentModel(role: role, model: model)
        }
    }
}

struct AgentModelChange: Sendable {
    enum Timing: String, Sendable { case next, now }

    let role: String
    let model: String
    let timing: Timing
}

struct AgentModelOptions: Decodable, Sendable {
    struct Choice: Decodable, Identifiable, Sendable {
        let id: String
        let label: String
        let freshConversation: Bool

        private enum CodingKeys: String, CodingKey { case id, label, freshConversation = "fresh_conversation" }
    }

    let role: String
    let root: String
    let team: String
    let current: Choice
    let choices: [Choice]
}

struct SettingsAgentModels: View {
    @ObservedObject var store: SettingsStore
    let row: SettingsRow
    let agents: [AgentModel]
    let hint: String
    @State private var role: String?
    @State private var options: AgentModelOptions?
    @State private var model: String?
    @State private var modelListFailed = false
    @State private var switchNow = false

    private var selected: AgentModel? { agents.first { $0.role == role } ?? agents.first }
    private var requested: AgentModelOptions.Choice? { options?.choices.first { $0.id == model } }

    var body: some View {
        VStack(alignment: .leading, spacing: SettingsLayout.lineGap) {
            Picker("Agent", selection: Binding(get: { selected?.role }, set: { role = $0 })) {
                ForEach(agents) { agent in
                    Text(verbatim: "\(agent.role) · \(agent.model.plain)").tag(Optional(agent.role))
                }
            }
            if let options, options.role == selected?.role {
                Picker("New model", selection: Binding(get: { requested?.id ?? options.current.id }, set: { model = $0 })) {
                    Text(verbatim: "\(options.current.label.plain) (Current)").tag(options.current.id)
                    ForEach(options.choices) { choice in
                        Text(verbatim: choice.label.plain).tag(choice.id)
                    }
                }
                .pickerStyle(.menu)
                if options.choices.isEmpty {
                    Text("No other models are available for this agent.").font(SettingsLayout.help)
                }
                if requested?.freshConversation == true {
                    Text("This model needs a new conversation when the agent restarts.").font(SettingsLayout.help)
                } else {
                    Toggle("Switch now if possible", isOn: $switchNow)
                        .disabled(requested == nil)
                }
                Button(SettingsWords.save, action: save)
                    .disabled(requested == nil)
                    .accessibilityLabel(SettingsWords.of(SettingsWords.save, row.name))
                    .accessibilityHint(hint)
            } else {
                Text(modelListFailed ? "The model choices could not be read." : "Reading model choices…")
                    .font(SettingsLayout.help)
                    .foregroundStyle(.secondary)
            }
        }
        .disabled(store.isBusy)
        .task(id: selected) {
            options = nil
            model = nil
            switchNow = false
            modelListFailed = false
            guard let selected else { return }
            do {
                let choices = try await store.modelOptions(for: selected.role)
                if !Task.isCancelled { options = choices }
            } catch {
                if !Task.isCancelled { modelListFailed = true }
            }
        }
    }

    private func save() {
        guard let selected, let requested else { return }
        let timing: AgentModelChange.Timing = switchNow && !requested.freshConversation ? .now : .next
        store.changeModel(row, AgentModelChange(role: selected.role, model: requested.id, timing: timing))
    }
}
