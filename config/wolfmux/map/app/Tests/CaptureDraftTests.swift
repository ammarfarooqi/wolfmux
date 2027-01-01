import Foundation

@main
struct CaptureDraftTests {
    static func main() throws {
        if CommandLine.arguments.dropFirst().first == "--live" {
            let roster = try CaptureRecipient.roster(from: FileHandle.standardInput.readDataToEndOfFile())
            let defaultLead = CaptureRecipient.preferred(in: roster, saved: nil)
            let ctoCount = roster.count { $0.team == "cto" }
            precondition(!roster.isEmpty)
            precondition((defaultLead != nil) == (ctoCount == 1))
            print("Live capture roster: \(roster.count) teams, \(ctoCount) CTO teams")
            return
        }
        let data = Data("""
        [{"root":"/one","project":"One","team":"cto"},
         {"root":"/two","project":"Two","team":"example"},
         {"root":"/one","project":"One","team":"cto"},
         {"root":"","project":"Invalid","team":"invalid"}]
        """.utf8)
        let roster = try CaptureRecipient.roster(from: data)
        precondition(roster.count == 2)
        precondition(CaptureRecipient.preferred(in: roster, saved: nil) == ["/one", "cto"])
        precondition(CaptureRecipient.preferred(in: roster, saved: ["/two", "example"]) == ["/two", "example"])
        precondition(CaptureRecipient.preferred(in: roster, saved: ["/gone", "cto"]) == ["/one", "cto"])
        precondition(CaptureRecipient.preferred(in: Array(roster.dropFirst()), saved: nil) == nil)
        let other = CaptureRecipient(root: "/other", project: "Other", team: "cto")
        precondition(CaptureRecipient.preferred(in: roster + [other], saved: nil) == nil)

        var draft = CaptureDraft(recipient: roster.first)
        precondition(draft.review() == nil)
        draft.line = "  Context\there  "
        draft.note = "A note.\n\t\tIndented.\n"
        precondition(draft.review()?.line == "Context here")
        precondition(draft.review()?.note == "A note.\n  Indented.")
        precondition(draft.reviewIssue == nil)
        draft.note = "A note with 🐺."
        precondition(draft.reviewIssue == nil)
        draft.note = "A note with 👩‍💻."
        precondition(draft.reviewIssue == "The emoji “👩‍💻” cannot be sent because it contains ZERO WIDTH JOINER (U+200D).")
        draft.note = "A note with \u{202E}."
        precondition(draft.reviewIssue == "RIGHT-TO-LEFT OVERRIDE (U+202E) cannot be sent.")
        draft.note = "A note with \u{0000}."
        precondition(draft.reviewIssue?.contains("U+0000") == true)
        draft.recipient = nil
        precondition(draft.review() == nil)
        print("Capture draft tests passed")
    }
}
