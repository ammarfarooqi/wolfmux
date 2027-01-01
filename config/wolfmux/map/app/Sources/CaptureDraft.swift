import Foundation

struct CaptureRecipient: Decodable, Hashable, Identifiable {
    let root: String
    let project: String
    let team: String
    var projectID: String? = nil
    var id: [String] { [root, team] }

    var label: String {
        "\(team) lead · \(project)"
    }

    static func roster(from data: Data) throws -> [Self] {
        let teams = try JSONDecoder().decode([Self].self, from: data)
        var seen = Set<[String]>()
        return teams.filter { !$0.team.isEmpty && !$0.root.isEmpty && seen.insert($0.id).inserted }
            .sorted { ($0.team, $0.project, $0.root) < ($1.team, $1.project, $1.root) }
    }

    static func preferred(in roster: [Self], saved: [String]?) -> [String]? {
        if let saved, roster.contains(where: { $0.id == saved }) { return saved }
        let cto = roster.filter { $0.team == "cto" }
        return cto.count == 1 ? cto.first?.id : nil
    }
}

struct CaptureDraft {
    var recipient: CaptureRecipient?
    var line = ""
    var note = ""
    var picture: URL?

    var reviewIssue: String? {
        for text in [line, note] {
            for character in text {
                let refused = character.unicodeScalars.filter(Self.isRefused)
                guard let scalar = refused.first else { continue }
                let code = String(format: "U+%04X", scalar.value)
                let name = scalar.properties.name ?? scalar.properties.nameAlias ?? "Unicode character"
                if refused.allSatisfy({ $0.value == 0x200D }),
                   character.unicodeScalars.contains(where: { $0.properties.isEmoji }) {
                    return "The emoji “\(character)” cannot be sent because it contains \(name) (\(code))."
                }
                return "\(name) (\(code)) cannot be sent."
            }
        }
        return nil
    }

    // Use the signed act's visible character categories. Review replaces tabs with spaces.
    private static func isRefused(_ scalar: Unicode.Scalar) -> Bool {
        if scalar == "\n" || scalar == "\t" { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .surrogate, .privateUse, .unassigned, .lineSeparator, .paragraphSeparator:
            return true
        default:
            return false
        }
    }

    func review() -> CaptureSubmission? {
        guard let recipient else { return nil }
        let line = line.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let note = note.replacingOccurrences(of: "\t", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty || !note.isEmpty || picture != nil else { return nil }
        return CaptureSubmission(recipient: recipient, line: line, note: note, picture: picture)
    }
}

struct CaptureSubmission {
    let recipient: CaptureRecipient
    let line: String
    let note: String
    let picture: URL?

    var sendWish: [String: Any]? {
        guard picture == nil else { return nil }
        return ["role": "lead", "line": line, "note": note, "picture": NSNull()]
    }
}

enum CaptureSendOutcome {
    case sent, cancelled, refused(String), uncertain(String)

    static let unconfirmedNotice = "Delivery is unconfirmed. Check the lead’s mail before sending again."
}
