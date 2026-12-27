import Foundation

extension BrowserURL {
    /// The same page to whoever wrote a note on it: as `isSamePage`, but another `#section` is a place in one document. A
    /// fragment that is a route (`#/users`, `#!/users`) is a page of its own.
    public static func isSameDocument(_ lhs: String, _ rhs: String) -> Bool {
        !lhs.isEmpty && isSamePage(withoutSection(lhs), withoutSection(rhs))
    }

    private static func withoutSection(_ url: String) -> String {
        guard let hash = url.firstIndex(of: "#") else { return url }
        let fragment = url[url.index(after: hash)...]
        return fragment.hasPrefix("/") || fragment.hasPrefix("!") ? url : String(url[..<hash])
    }
}
