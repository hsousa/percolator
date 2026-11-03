import Foundation

/// Which navigations a browser tab's web view lets through (#255). The page runs with the app's privileges, so its main
/// frame only ever shows http(s) or `about:` pages; a link activation (script `click()` included) to `mailto:` or `tel:`
/// goes to the system's app; every other scheme is cancelled silently. Pure.
public enum BrowserNavigation {
    public enum Decision: Equatable, Sendable {
        case allow, cancel, openExternally
    }

    /// The only schemes a page may hand to the system.
    static let externalAllowed: Set<String> = ["mailto", "tel"]

    /// A navigation in the tab's web view. Sub-frames are the page's business; the main frame loads only http(s) and
    /// `about:`, else a link activation to `mailto:`/`tel:` opens outside, and anything else is cancelled.
    public static func decide(url: String, isMainFrame: Bool, isLinkActivated: Bool) -> Decision {
        guard isMainFrame else { return .allow }
        if BrowserURL.isWeb(url) || scheme(of: url) == "about" { return .allow }
        return external(url, isLinkActivated: isLinkActivated)
    }

    /// A `target=_blank` link or `window.open`: an http(s) page loads in this tab; a clicked external link opens outside.
    public static func popup(url: String, isLinkActivated: Bool) -> Decision {
        if BrowserURL.isWeb(url) { return .allow }
        return external(url, isLinkActivated: isLinkActivated)
    }

    private static func external(_ url: String, isLinkActivated: Bool) -> Decision {
        guard isLinkActivated, let scheme = scheme(of: url), externalAllowed.contains(scheme) else { return .cancel }
        return .openExternally
    }

    /// The URL's scheme, lowercased; nil without one.
    static func scheme(of url: String) -> String? {
        guard let range = url.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:"#, options: .regularExpression) else { return nil }
        return url[range].dropLast().lowercased()
    }
}
