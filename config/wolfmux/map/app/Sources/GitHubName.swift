import Foundation

/// The names GitHub can give, as patterns: ASCII only, nothing to encode, no path of its own.
enum GitHubName {
    static let owner = "[A-Za-z0-9][A-Za-z0-9_-]{0,38}"
    static let repository = #"(?!\.{1,2}(?![A-Za-z0-9._-]))[A-Za-z0-9._-]{1,100}"#

    static func isLogin(_ text: String) -> Bool { matches(text, owner) }
    /// `owner/name`.
    static func isRepository(_ text: String) -> Bool { matches(text, owner + "/" + repository) }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: #"\A(?:"# + pattern + #")\z"#, options: .regularExpression) != nil
    }
}
