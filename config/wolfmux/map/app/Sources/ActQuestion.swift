import CryptoKit
import Foundation

/// What the page may ask for: one act of teamctl's closed list, or one of the two acts on a team.
enum ActKind: Equatable {
    case act(String), teamFound, teamEnd
    static let capture = Self.act("capture-send")

    /// The names of the page. teamctl decides whether an act exists.
    init?(page name: String) {
        switch name {
        case "team-found": self = .teamFound
        case "team-end": self = .teamEnd
        default:
            guard name.count <= 40, name.range(of: "^[a-z][a-z-]*$", options: .regularExpression) != nil else { return nil }
            self = .act(name)
        }
    }

    /// The name in the signed body.
    var signedName: String {
        switch self {
        case .act(let name): return name
        case .teamFound: return "found"
        case .teamEnd: return "end"
        }
    }

    /// The first line of the signed bytes, as in mapact.py and teamact.py.
    var purpose: String {
        switch self {
        case .act: return "wolfmux map: do this one act as the human"
        case .teamFound: return "wolfmux map: found this one team as the human"
        case .teamEnd: return "wolfmux map: end this one team as the human"
        }
    }

    var heading: String {
        switch self {
        case .act: return "Do this as you?"
        case .teamFound: return "Start this team as you?"
        case .teamEnd: return "End this team as you?"
        }
    }

    /// What the system's prompt says after "Wolfmux Map is trying to".
    func reason(code: String) -> String {
        switch self {
        case .act: return "do this one act as you. Code \(code)"
        case .teamFound: return "start this team as you. Code \(code)"
        case .teamEnd: return "end this team as you. Code \(code)"
        }
    }

    fileprivate var words: [String] {
        if case .act = self { return ["map", "act"] }
        return ["map", "team"]
    }
}

/// A page request names the act and its target. Capture requests come from the native composer.
struct ActRequest {
    static let limit = 65536
    let kind: ActKind
    let team: String
    let expectedRoot: String?
    private let project: String?
    private let wish: [String: Any]

    /// nil for anything but exactly {act, project, team, wish}. Only a new team may come without a project:
    /// the person then chooses its folder in a window of the app.
    init?(_ body: Any) {
        guard let body = body as? [String: Any], Set(body.keys) == ["act", "project", "team", "wish"],
              let kind = (body["act"] as? String).flatMap(ActKind.init(page:)),
              kind != .capture,
              let team = body["team"] as? String, let wish = body["wish"] as? [String: Any] else { return nil }
        project = body["project"] as? String
        guard project != nil || (kind == .teamFound && body["project"] is NSNull) else { return nil }
        switch kind {
        case .act: break
        case .teamFound:
            guard Set(wish.keys).isSubset(of: ["purpose", "model"]), wish.values.allSatisfy({ $0 is String }) else { return nil }
        case .teamEnd:
            guard wish.isEmpty else { return nil }
        }
        self.kind = kind
        self.team = team
        self.expectedRoot = nil
        self.wish = wish
        guard JSONSerialization.isValidJSONObject(wish), given(people: [], folder: nil) != nil else { return nil }
    }

    init?(capture: CaptureSubmission) {
        guard let projectID = capture.recipient.projectID, !projectID.isEmpty,
              let wish = capture.sendWish else { return nil }
        self.kind = .capture
        self.team = capture.recipient.team
        self.expectedRoot = capture.recipient.root
        self.project = projectID
        self.wish = wish
        guard given(people: [], folder: nil) != nil else { return nil }
    }

    var needsFolder: Bool { project == nil }

    /// The line for teamctl's stdin. `people`: the roles with a person at work that were ticked in the sheet.
    func given(people: [String], folder: String?) -> String? {
        var line: [String: Any] = ["team": team]
        if let project { line["project"] = project } else { line["folder"] = folder ?? "" }
        switch kind {
        case .act: line["wish"] = wish
        case .teamFound: line.merge(wish) { ours, _ in ours }
        case .teamEnd: line["people"] = people
        }
        guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
              data.count <= ActRequest.limit else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// One act that waits, as teamctl gives it out.
struct ActQuestion: Decodable, Equatable {
    let v: Int
    let id: String
    let act: String
    let data: String
    let number: String
    let ends: Int
    let body: String
    let key: String
    let alone: Bool
    /// Roles with a person at work that are not ticked yet.
    let tick: [String]

    struct Shown: Decodable, Equatable {
        let v: Int
        let act: String
        let team: String
        let root: String?
        let text: String
    }

    static let unreadable = "Wolfmux answered with something this app cannot read."

    /// Only an answer to exactly this request, for the data folder that the map shows.
    static func read(_ output: Data, for request: ActRequest, dataFolder: String) throws -> ActQuestion {
        guard let question = try? JSONDecoder().decode(ActQuestion.self, from: output), question.v == 1,
              question.id.range(of: "^[A-Za-z0-9_-]{1,64}$", options: .regularExpression) != nil,
              question.number.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil,
              let shown = question.shown, shown.v == 1, !shown.text.isEmpty else { throw TouchProblem(unreadable) }
        guard question.data == TouchQuestion.realPath(dataFolder) else {
            throw TouchProblem("Wolfmux read the request from another data folder.")
        }
        let wanted = request.kind.signedName
        guard question.act == wanted, shown.act == wanted, shown.team == request.team else {
            throw TouchProblem("Wolfmux answered about something else than you asked for.")
        }
        if let root = request.expectedRoot, shown.root != root {
            throw TouchProblem("Wolfmux answered about a different project than the one you chose.")
        }
        return question
    }

    var shown: Shown? { try? JSONDecoder().decode(Shown.self, from: Data(body.utf8)) }

    /// The same bytes as Family.message() in signedact.py, which checks the signature over them.
    func message(_ kind: ActKind) -> Data {
        let digest = SHA256.hash(data: Data(body.utf8)).map { String(format: "%02x", $0) }.joined()
        return Data("""
            \(kind.purpose)
            v1
            data \(data)
            request \(id)
            digest \(digest)
            number \(number)
            ends \(ends)

            """.utf8)
    }

    /// Stands in the prompt and beside the text.
    func code(_ kind: ActKind) -> String {
        let text = Base32.digest(of: message(kind), length: 6)
        return "\(text.prefix(3))-\(text.suffix(3))"
    }

    func secondsLeft(at now: Date = Date()) -> Double { Double(ends) - now.timeIntervalSince1970 }
}

/// The one word that the page gets back.
enum ActWord: String {
    case done, partly, failed, running, unknown, refused, cancelled, busy, off
}

/// The commands of teamctl for one signed act. Every decision is teamctl's.
struct ActCommands {
    private static let secondsToRead = 60.0
    static let captureSendSeconds = 60.0
    let touch: TouchCommands
    var captureSendSeconds = ActCommands.captureSendSeconds

    struct Outcome {
        let word: ActWord
        let text: String
    }

    /// The acts that are switched on.
    func switchedOn() throws -> [String] {
        guard let names = try? JSONDecoder().decode([String].self, from: touch.run(["map", "act", "on"], limit: ActCommands.secondsToRead)) else {
            throw TouchProblem(ActQuestion.unreadable)
        }
        return names
    }

    func ask(_ request: ActRequest, people: [String], folder: String?) throws -> ActQuestion {
        guard let given = request.given(people: people, folder: folder) else { throw TouchProblem("This request is too long.") }
        let said = try touch.run(request.kind.words + ["ask", request.kind.signedName], given: given, limit: ActCommands.secondsToRead)
        return try ActQuestion.read(said, for: request, dataFolder: touch.dataFolder)
    }

    /// Hands in the signature once. A capture shares its deadline with the follow-up status read.
    func answer(_ question: ActQuestion, _ kind: ActKind, signature: Data) -> Outcome {
        let deadline: DispatchTime? = kind == .capture ? .now() + captureSendSeconds : nil
        do {
            let said = try touch.run(kind.words + ["answer", question.id], given: signature.base64EncodedString() + "\n",
                                     deadline: deadline)
            return Outcome(word: .done, text: String(decoding: said, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
        } catch is TouchCommands.DeadlineReached {
            return Outcome(word: .unknown, text: "")
        } catch {
            let problem = error as? TouchProblem ?? TouchProblem("\(error)", maybeSent: true)
            return Outcome(word: problem.maybeSent ? cameOf(question, kind, deadline: deadline) : .refused, text: problem.text)
        }
    }

    /// teamctl wrote down before the act that it begins, so its record knows more than an exit code.
    private func cameOf(_ question: ActQuestion, _ kind: ActKind, deadline: DispatchTime?) -> ActWord {
        struct Said: Decodable { let state: String }
        let limit = deadline == nil ? ActCommands.secondsToRead : nil
        guard let said = try? touch.run(kind.words + ["state", question.id], limit: limit, deadline: deadline),
              let state = try? JSONDecoder().decode(Said.self, from: said).state else { return .unknown }
        switch state {
        case "open", "none": return .refused
        case "done", "partly", "failed", "running": return ActWord(rawValue: state) ?? .unknown
        default: return .unknown
        }
    }
}
