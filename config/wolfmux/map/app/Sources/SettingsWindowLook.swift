import SwiftUI

// Every size and every word of the settings window that does not come from teamctl. The design changes
// this file; the views and the store stay as they are.

enum SettingsLayout {
    static let window = NSSize(width: 860, height: 620)
    static let smallest = NSSize(width: 680, height: 440)
    static let sidebar: CGFloat = 220
    static let inset: CGFloat = 12
    static let lineGap: CGFloat = 4
    static let factGap: CGFloat = 12
    static let numberField: CGFloat = 110
    static let textField: CGFloat = 220
    static let sheet: CGFloat = 460
    static let sheetGap: CGFloat = 14
    static let listHeight: CGFloat = 240
    static let listInset = NSSize(width: 8, height: 8)
    static let listFont = NSFont.preferredFont(forTextStyle: .body)

    static let help = Font.callout
    static let fact = Font.caption
    static let realName = Font.caption.monospaced()
    static let command = Font.callout.monospaced()
}

enum SettingsWords {
    static let title = "Settings"
    static let search = "Search settings"
    static let clearSearch = "Clear search"
    static let sections = "Sections"
    static let picker = "Show for"
    static let allTeams = "All teams (default)"
    static let thisMac = "This Mac"
    static let loading = "Reading the settings…"
    static let tryAgain = "Try Again"

    static func title(of section: SettingsSection) -> String {
        switch section {
        case .providers: "Providers and keys"
        case .models: "Models"
        case .safety: "Safety and permissions"
        case .teams: "How teams work"
        case .context: "Context and memory"
        case .notifications: "Notifications and waking"
        case .appearance: "Appearance and Map"
        case .github: "GitHub"
        case .disk: "Disk and clean-up"
        case .advanced: "Advanced"
        case .fixed: "Not changeable here"
        }
    }

    static func symbol(of section: SettingsSection) -> String {
        switch section {
        case .providers: "key"
        case .models: "cpu"
        case .safety: "hand.raised"
        case .teams: "person.3"
        case .context: "text.book.closed"
        case .notifications: "bell"
        case .appearance: "map"
        case .github: "arrow.triangle.pull"
        case .disk: "internaldrive"
        case .advanced: "slider.horizontal.3"
        case .fixed: "lock"
        }
    }

    static func place(_ place: SettingsPlace) -> String {
        guard let project = place.project?.name.plain else { return thisMac }
        return "\(project): \(place.team?.plain ?? allTeams)"
    }

    // One row.
    /// About this window only: a terminal can change these too, and an agent can change what is not protected.
    static let needsTouch = "This window asks for Touch ID"
    static let backToDefault = "Back to Default"
    static let save = "Save"
    static let saveKey = "Save Key"
    static let replaceKey = "Replace Key"
    static let removeKey = "Remove Key"
    static let newKey = "New key"
    static let keyStored = "Key stored"
    static let noKey = "No key"
    static let noValue = "Not set"
    static let emptyValue = "Empty"
    static let unknownValue = "Unknown"
    static let saving = "Saving…"
    static let saved = "Saved."
    static let inTerminal = "Change this in the terminal for now:"
    static let nextVersion = "This version cannot change this."
    static let copy = "Copy Command"

    // The logins of GitHub's repositories.
    static let automaticLogin = "Choose automatically"
    static let lookingForLogin = "Finds a signed-in GitHub account automatically."
    static let otherLogin = "Use another account"
    static let noGitHubAccount = "No signed-in account can see this repository."
    static let noGitHubAccess = "The account you chose cannot see this repository."
    static func expiredGitHubSignIn(_ login: String?) -> String {
        (login.map { "The GitHub sign-in of \($0)" } ?? "A GitHub sign-in") + " has expired. Run gh auth login on this Mac."
    }
    static func githubAccount(_ login: String, source: GitHubRepository.LoginSource) -> String {
        source == .detected ? "\(login), found automatically" : "\(login), set by you"
    }
    static let login = "Login name"
    static let addRepository = "Add a repository override"
    static let repositoryToAdd = "Repository to add"
    static let loginToAdd = "Login name for the added repository"
    static let repository = "owner/name"
    static let add = "Add"
    static let badLogin = "A GitHub login has letters, digits and hyphens only."
    static let badRepository = "Write the repository as owner/name."
    static let loginsMoved = "The logins have changed since they were shown. Choose the change again."
    static let tooManyLogins = "That is more than this setting can hold. Take a repository away first."

    static func realName(_ id: String) -> String { "Real name: \(id.plain)" }
    static func takesEffect(_ when: String) -> String { "Takes effect: \(when.plain)" }
    static func defaultIs(_ value: String) -> String { "Default: \(value.isEmpty ? emptyValue.lowercased() : value.plain)" }
    static func backToDefault(of name: String) -> String { "\(backToDefault): \(name.plain)" }
    static func of(_ action: String, _ name: String) -> String { "\(action): \(name.plain)" }

    /// For whom a change of this row counts.
    static func forWhom(_ row: SettingsRow, at place: SettingsPlace) -> String {
        switch row.place {
        case .team where place.team != nil: "For team \(place.team?.plain ?? "")"
        case .team, .project: place.project.map { "For all teams of \($0.name.plain)" } ?? "For all teams"
        case .owner, .keychain, .login, .app, .none: "For this Mac"
        }
    }

    static func source(_ row: SettingsRow, at place: SettingsPlace) -> String {
        switch row.source {
        case .own: row.place == .team && place.team != nil ? "Set for this team" : "Set by you"
        case .project: place.project.map { "Set for all teams of \($0.name.plain)" } ?? "Set for all teams"
        case .default: "Default"
        case .unset: "Not set"
        }
    }

    static func notANumber(min: Int?, max: Int?) -> String {
        switch (min, max) {
        case let (min?, max?): "Type a whole number from \(String(min)) to \(String(max))."
        case let (min?, nil): "Type a whole number, \(String(min)) or more."
        case let (nil, max?): "Type a whole number, \(String(max)) or less."
        case (nil, nil): "Type a whole number."
        }
    }

    static func savedOtherwise(_ value: String) -> String { "Saved, but Wolfmux now says: \(value.plain)" }
    static let invalidKey = "Enter a key with 8 to 512 characters and no spaces or line breaks."
    static let keyInAnswer = "The key was not saved: the answer was not safe to show."
    static let keyStateUnknown = "It is not known whether a key is stored."

    // The list as a whole.
    static let listUnreadable = "The settings could not be read. Wolfmux may need an update."
    static let listTooNew = "This Wolfmux is newer than the app. Update Wolfmux Map to see the settings."
    static let noTeamctl = "Wolfmux could not be started."
    static let listTooSlow = "Wolfmux did not answer in time."
    static let listOfAnother = "Wolfmux answered for another team, so nothing is shown."
    static let teamsUnreadable = "The teams could not be read."
    static let nothingHere = "No options here."

    static func unreadable(_ count: Int) -> String {
        count == 1 ? "1 option could not be read." : "\(count) options could not be read."
    }

    static func nothingFound(_ text: String) -> String { "No option matches “\(text.plain)”." }

    // The question before the finger.
    static func touchTitle(_ name: String) -> String { "Change “\(name.plain)”?" }
    static let from = "From"
    static let to = "To"
    static let whom = "For"
    static let loosens = "What it loosens"
    static let loosensUnknown = "Wolfmux did not say. This is a protected option."
    static let code = "Code"
    static func touchReason(_ code: String) -> String { "change the one setting you see in its window (code \(code))" }
    static let oneTouch = "One touch counts for this one change."
    static let changes = "The changes"
    static let toTheEnd = "Go to the end of the changes"
    static let readToTheEnd = "Scroll to the end of the changes to continue."
    static let useTouch = "Continue with Touch ID"
    static let waitingForTouch = "Waiting for Touch ID…"
    static let noSensor = "This Mac has no Touch ID sensor ready. Make this change in a terminal:"
    static let sensorUnavailable = "This Mac has no Touch ID sensor ready."
    static let touchNotSetUp = "Touch ID is not set up yet. Set it up in Safety, Touch ID."
    static let touchFailed = "You can make this change in a terminal instead:"
    static let noReason = "Wolfmux refused this change without a reason."
    static let unreadableAnswer = "Wolfmux answered with something this app cannot read. Nothing was changed."
    static let cannotBeSet = "This cannot be set here."
    static let questionTooOld = "This took too long. Nothing was changed. Choose the change again."
    static let stopped = "You cancelled. Nothing was changed."
    static let maybeChanged = "Wolfmux stopped in the middle. Look at the value before you try again."
    static let changedUnread = "Changed, but the new value could not be read."
    static let cancel = "Cancel"
    static let close = "Close"

    // The app's own switch.
    static let typingName = "Let me type into agents"
    static let typingHelp = "Asks once for Touch ID or your Mac password. Then you can type on any agent's screen in this app, until you turn it off."
    static let typingLimit = "This does not protect against other programs that run under your account."
    static let typingSince = "On since"
}
