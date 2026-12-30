import AppKit
import WebKit

/// The one address outside the map that the map can open: a pull request on GitHub, in the
/// person's browser. The Map window itself never goes there.
enum PullRequestLink {
    /// Compared with the whole address as text, so a user, port, query, fragment, further path or
    /// encoded character never has to be recognised as such: it is simply not this form.
    private static let form = #"\Ahttps://github\.com/"# + GitHubName.owner + "/" + GitHubName.repository
        + #"/pull/[1-9][0-9]{0,9}\z"#

    static func isAddress(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.absoluteString.range(of: form, options: .regularExpression) != nil
    }

    /// A link the map's own page shows, followed. A script can still do that by itself
    /// (`link.click()`), so the caller also asks for the press.
    @MainActor
    static func isFollowed(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType == .linkActivated, isAddress(action.request.url) else { return false }
        // No frame: a link for a new tab. Such a tab opens in the browser, never in the app.
        return action.sourceFrame.isMainFrame && action.targetFrame?.isMainFrame != false
    }
}
