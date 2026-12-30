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

    /// A link the map's own page shows, followed. A script can do that by itself (`link.click()`),
    /// so the caller also asks `LinkPress`.
    @MainActor
    static func isFollowed(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType == .linkActivated, isAddress(action.request.url) else { return false }
        // No frame: a link for a new tab. Such a tab opens in the browser, never in the app.
        return action.sourceFrame.isMainFrame && action.targetFrame?.isMainFrame != false
    }
}

/// The link the person just pressed. A script of the app's own, in a world the page cannot reach, reports
/// it; the browser engine marks which clicks came from the mouse or the keyboard (`isTrusted`).
@MainActor
final class LinkPress: NSObject, WKScriptMessageHandler {
    private static let name = "linkPress"
    private static let seconds: TimeInterval = 2
    private static let script = """
        window.addEventListener('click', (event) => {
          if (!event.isTrusted) return;
          const link = event.composedPath().find((one) => one instanceof HTMLAnchorElement && one.href);
          window.webkit.messageHandlers.\(name).postMessage(link ? link.href : '');
        }, true);
        """
    private var address = ""
    private var press = OneTime(seconds: LinkPress.seconds)

    func watch(_ content: WKUserContentController) {
        let world = WKContentWorld.world(name: LinkPress.name)
        content.add(self, contentWorld: world, name: LinkPress.name)
        content.addUserScript(WKUserScript(source: LinkPress.script, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: world))
    }

    func userContentController(_ content: WKUserContentController, didReceive message: WKScriptMessage) {
        address = message.frameInfo.isMainFrame ? message.body as? String ?? "" : ""
        press.begin(ProcessInfo.processInfo.systemUptime)
    }

    /// Whether this very address was pressed just now. Each press answers yes once.
    func take(_ url: URL) -> Bool {
        guard address == url.absoluteString else { return false }
        address = ""
        return press.take(ProcessInfo.processInfo.systemUptime)
    }
}
