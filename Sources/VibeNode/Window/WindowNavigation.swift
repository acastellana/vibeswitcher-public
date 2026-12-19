import Foundation

/// What the web view may load (docs/superpowers/specs/2026-12-08-v2-mac-window.md, "What the web view may load"): only the
/// node's own origin, exactly. Every other web address opens in the default browser and is never loaded in the window;
/// every other kind of address goes nowhere. Pure: the window's navigation delegate asks, and a test asks the same.
public enum WindowNavigation {
    public enum Decision: Equatable, Sendable {
        /// Load it in the window.
        case load
        /// Cancel it here and hand it to the default browser.
        case openInBrowser
        /// Cancel it; nothing opens it.
        case cancel
    }

    /// The decision for `url`, the node's page being at `allowed` (`WindowAddress.url`): scheme, host and port all equal
    /// (`http`, `127.0.0.1`, the port: `localhost` and `[::1]` are other origins, as the node's gate has them), no
    /// credentials in it. Another `http`/`https` address (any host) and a `mailto` go to the browser. `about:blank` loads
    /// (a view's own start); everything else (file, javascript, data, blob, ftp, custom schemes, no scheme) is cancelled.
    public static func decide(_ url: URL?, allowed: URL?) -> Decision {
        guard let url, let scheme = url.scheme?.lowercased() else { return .cancel }
        switch scheme {
        case "http", "https":
            guard url.user == nil, url.password == nil else { return .cancel }
            if let allowed, sameOrigin(url, allowed) { return .load }
            guard url.host?.isEmpty == false else { return .cancel }
            return .openInBrowser
        case "mailto":
            return .openInBrowser
        case "about":
            return url.absoluteString == "about:blank" ? .load : .cancel
        default:
            return .cancel
        }
    }

    /// Whether two addresses are the same origin: scheme, host and port (the default port made explicit).
    public static func sameOrigin(_ first: URL, _ second: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil) }
        return first.scheme?.lowercased() == second.scheme?.lowercased() && first.host?.lowercased() == second.host?.lowercased()
            && port(first) == port(second) && first.host != nil
    }

    /// A new window (`window.open`, `target=_blank`) never makes a second view: the same decision, and `load` means this view.
    public static func decideNewWindow(_ url: URL?, allowed: URL?) -> Decision { decide(url, allowed: allowed) }
}
