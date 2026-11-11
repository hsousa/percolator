import Foundation
import PercolatorProtocol

/// Keeps every `files.*` path inside its session's workspace. The only code that decides confinement; `host.browse`
/// (unconfined) never comes through here.
enum Confinement {
    /// `path` (workspace-relative, `""` = the root) as a canonical URL: the canonical `root` or under it. Symlinks of the
    /// root and of the target (or of its deepest existing ancestor, for a path that doesn't exist) are resolved before the
    /// check, so a link out of the workspace is refused wherever it sits. The result may not exist; reading it says so.
    static func resolve(relative path: String, in root: URL) throws -> URL {
        guard !path.contains("\0") else { throw ProtocolError(code: .invalidRequest, message: "A path can't contain NUL") }
        guard !path.hasPrefix("/") else { throw outside(path) }
        let components = path.split(separator: "/").filter { $0 != "." }
        // Clients only send paths the daemon listed: any `..` is refused, even one that would stay inside.
        guard !components.contains("..") else { throw outside(path) }
        let base = root.canonicalized
        var candidate = base
        for component in components { candidate.append(path: String(component), directoryHint: .inferFromPath) }
        let resolved = candidate.canonicalized
        guard isInside(resolved.path, base.path, caseInsensitive: base.isOnCaseInsensitiveVolume) else { throw outside(path) }
        return resolved
    }

    /// An absolute `path` (or `~/…`, expanded against `home`) as `lexical` (`TouchedPaths.lexical`: as written, empty and
    /// `.` components dropped) and `url` (`parentCanonicalized`), and whether `url` is `root` or under it (ADR 0004: a path
    /// outside it is readable only when the session's agents touched it). NUL `invalidRequest`; any `..` component
    /// `outsideWorkspace`, as `resolve`.
    static func resolve(absolute path: String, in root: URL, home: String) throws -> (url: URL, lexical: String, inside: Bool) {
        guard !path.contains("\0") else { throw ProtocolError(code: .invalidRequest, message: "A path can't contain NUL") }
        let expanded = path.hasPrefix("~/") ? home + "/" + path.dropFirst(2) : path
        guard expanded.hasPrefix("/"), let lexical = TouchedPaths.lexical(expanded) else { throw outsideError }
        let resolved = parentCanonicalized(lexical)
        let base = root.canonicalized
        return (resolved, lexical, isInside(resolved.path, base.path, caseInsensitive: base.isOnCaseInsensitiveVolume))
    }

    /// `path` (absolute, lexical) with its folder canonicalized (`/tmp/a` -> `/private/tmp/a`) but its last component
    /// kept: a file that is (or became) a symlink stays one, so a reader's `O_NOFOLLOW_ANY` refuses it instead of reading
    /// whatever it points at.
    static func parentCanonicalized(_ path: String) -> URL {
        let url = URL(filePath: path)
        guard url.pathComponents.count > 1 else { return url }
        return url.deletingLastPathComponent().canonicalized.appending(path: url.lastPathComponent)
    }

    /// `path` with `.` and empty components dropped (`src`, `src/`, `./src` → `src`), as `resolve` reads it. A path
    /// `resolve` refuses for its shape (NUL, leading `/`) comes back unchanged, so it is still refused.
    static func normalized(_ path: String) -> String {
        guard !path.contains("\0"), !path.hasPrefix("/") else { return path }
        return path.split(separator: "/").filter { $0 != "." }.joined(separator: "/")
    }

    /// `path` is `root` or under it, component by component, ignoring case when the volume does.
    static func isInside(_ path: String, _ root: String, caseInsensitive: Bool) -> Bool {
        let inner = path.split(separator: "/")
        let outer = root.split(separator: "/")
        guard inner.count >= outer.count else { return false }
        return zip(inner, outer).allSatisfy { pair in
            caseInsensitive
                ? URL.pathsMatch(String(pair.0), String(pair.1), caseInsensitive: true)
                : pair.0.utf8.elementsEqual(pair.1.utf8)
        }
    }

    private static func outside(_ path: String) -> ProtocolError { outsideError }

    /// Never names the path.
    static let outsideError = ProtocolError(code: .outsideWorkspace, message: "That path is outside the session's folder.")
}
