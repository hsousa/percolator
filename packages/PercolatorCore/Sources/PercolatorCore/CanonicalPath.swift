import Foundation

extension URL {
    /// The canonical URL via realpath(3), matching what git and `realpath` report
    /// (Foundation's `resolvingSymlinksInPath()` strips `/private` on macOS and disagrees).
    /// A path that doesn't exist yet is canonicalized through its deepest existing ancestor. `..` applies to what the
    /// component before it resolves to, as the kernel does (`root/link/..` = the parent of the link's target), never
    /// textually first; only a `..` that undoes a missing component is textual (nothing there exists to follow).
    public var canonicalized: URL {
        guard let (resolved, missing) = resolvedPrefix() else { return self }
        // The hint from the file system: a directory keeps its trailing slash, a file never gets one (#476).
        var result = URL(fileURLWithPath: resolved)
        for component in missing { result.append(path: component, directoryHint: .inferFromPath) }
        return result
    }

    /// The realpath(3) of the existing part of this path plus the missing components after it (no `.`/`..` left).
    /// Walks the raw components (Foundation's `standardizedFileURL` may collapse `..` textually, wrong past a symlink):
    /// a name extends the resolved prefix while it resolves (a dangling link, a component under a file or an unreadable
    /// one counts as missing), `..` drops the last missing component, else goes to the resolved prefix's parent. Nil
    /// when not even `/` resolves.
    private func resolvedPrefix() -> (resolved: String, missing: [String])? {
        let raw = unresolvedAbsolutePath
        if let whole = Self.realpath(raw) { return (whole, []) }
        let components = raw.split(separator: "/").map(String.init)
        // The walk starts at the deepest existing ancestor within the leading `..`-free run of components (peeled from its
        // end): without `..`, realpath of a prefix is where the walk would get to, and no longer prefix resolves once a
        // shorter one doesn't. The whole path already failed, so a run spanning it starts one short.
        let run = components.firstIndex(of: "..") ?? components.count
        var start = run < components.count ? run : max(run - 1, 0)
        var found: String?
        while true {
            found = Self.realpath("/" + components[..<start].joined(separator: "/"))
            if found != nil || start == 0 { break }
            start -= 1
        }
        guard var resolved = found else { return nil }
        var missing: [String] = []
        for component in components[start...] {
            switch component {
            case ".":
                continue
            case "..":
                if missing.popLast() == nil { resolved = (resolved as NSString).deletingLastPathComponent }
            default:
                if missing.isEmpty, let next = Self.realpath(resolved == "/" ? "/" + component : resolved + "/" + component) {
                    resolved = next
                } else {
                    missing.append(component)
                }
            }
        }
        return (resolved, missing)
    }

    private static func realpath(_ path: String) -> String? {
        guard let resolved = Darwin.realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// This URL's absolute path with `.`/`..` as written. A relative file URL's `path` is already collapsed against its
    /// base, so its base and `relativePath` are joined instead. Assumes a directory base (as `fileURLWithPath:` relative
    /// URLs have: the working directory); a file base would be joined under, not replaced as URL resolution does.
    private var unresolvedAbsolutePath: String {
        if let baseURL, !relativePath.hasPrefix("/") { return baseURL.path + "/" + relativePath }
        return URL(fileURLWithPath: path).path
    }
}

extension URL {
    /// Whether the volume holding this path (or its deepest existing ancestor, found as `canonicalized` finds it, `..`
    /// after a symlink applied to the link's target) ignores case in names, as default APFS does. An unreadable answer
    /// counts as case-sensitive: paths then stay distinct.
    public var isOnCaseInsensitiveVolume: Bool {
        guard let (resolved, _) = resolvedPrefix() else { return false }
        let values = try? URL(fileURLWithPath: resolved).resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
        return values?.volumeSupportsCaseSensitiveNames == false
    }

    /// Whether two paths name the same place: exactly, or ignoring case when the volume does.
    public static func pathsMatch(_ lhs: String, _ rhs: String, caseInsensitive: Bool) -> Bool {
        caseInsensitive ? lhs.compare(rhs, options: .caseInsensitive) == .orderedSame : lhs == rhs
    }
}
