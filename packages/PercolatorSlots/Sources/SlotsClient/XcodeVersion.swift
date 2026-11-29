import Foundation

// ADR 0031: what a `.xcode-version` asks for and which installed Xcode (`xcslot xcode list`) it names: one rule for the
// shims and the daemon's `DEVELOPER_DIR` choice.

public typealias InstalledXcode = SlotsXcodes.Xcode

/// What a `.xcode-version` asks for.
public struct XcodeWant: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// `27B52`: that build exactly.
        case build(String)
        /// `27.2`, `27.2.1`, `27.3 beta 2`: that version (trailing zeros ignored); a beta only matches a beta.
        case version([Int], beta: Bool, betaNumber: Int?)
        /// `27`: the newest release of it.
        case major(Int)
    }

    public var kind: Kind
    /// The file's line as written (for the fail-open note).
    public var text: String
}

public enum XcodeVersionFile {
    public static let name = ".xcode-version"

    /// The first line that isn't blank or a `#` comment. Nil when it is neither a version nor a build.
    public static func parse(_ contents: String) -> XcodeWant? {
        let line = contents.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let line else { return nil }
        if line.wholeMatch(of: /[0-9]+[A-Z][0-9]+[a-z]?/) != nil { return XcodeWant(kind: .build(line), text: line) }
        guard let match = line.wholeMatch(of: /([0-9]+(?:\.[0-9]+){0,2})(?:[ _-]*((?i:beta|b))[ ._-]*([0-9]+)?)?/) else { return nil }
        let components = match.1.split(separator: ".").compactMap { Int($0) }
        let beta = match.2 != nil
        if components.count == 1, !beta, let major = components.first { return XcodeWant(kind: .major(major), text: line) }
        return XcodeWant(kind: .version(components, beta: beta, betaNumber: match.3.flatMap { Int($0) }), text: line)
    }

    /// The Xcode `want` names among `xcodes`, nil when none is installed. Exact version: a release before a beta, then
    /// the newest build.
    public static func match(_ want: XcodeWant, in xcodes: [InstalledXcode]) -> InstalledXcode? {
        switch want.kind {
        case .build(let build):
            return xcodes.first { $0.build == build }
        case .major(let major):
            return xcodes.filter { !$0.beta && XcodeOrder.components($0.version).first == major }.max(by: XcodeOrder.older)
        case .version(let components, let beta, let number):
            let wanted = XcodeOrder.trimmed(components)
            let candidates = xcodes.filter { xcode in
                guard XcodeOrder.trimmed(XcodeOrder.components(xcode.version)) == wanted else { return false }
                guard beta else { return true }
                return xcode.beta && (number == nil || xcode.betaNumber == nil || number == xcode.betaNumber)
            }
            return candidates.filter { !$0.beta }.max(by: XcodeOrder.older) ?? candidates.max(by: XcodeOrder.older)
        }
    }

    /// The nearest `.xcode-version` from `directory` up to `root` (both canonical; `root` = the checkout's top, or
    /// `directory` itself outside a checkout). Nil when there is none or `directory` isn't under `root`.
    public static func locate(from directory: String, root: String, exists: (String) -> Bool) -> String? {
        guard directory == root || directory.hasPrefix(root == "/" ? "/" : root + "/") else { return nil }
        var dir = directory
        while true {
            let candidate = (dir == "/" ? "" : dir) + "/" + name
            if exists(candidate) { return candidate }
            guard dir != root, dir != "/" else { return nil }
            dir = (dir as NSString).deletingLastPathComponent
        }
    }
}

/// Newest-first order of Xcodes: version, then build (`27C5050a` after `27C49`), a release after a beta of the same.
public enum XcodeOrder {
    public static func components(_ version: String) -> [Int] {
        version.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }

    public static func trimmed(_ components: [Int]) -> [Int] {
        var result = components
        while result.count > 1, result.last == 0 { result.removeLast() }
        return result
    }

    /// True when `a` is older than `b`.
    public static func older(_ a: InstalledXcode, _ b: InstalledXcode) -> Bool {
        let (va, vb) = (trimmed(components(a.version)), trimmed(components(b.version)))
        if va != vb { return va.lexicographicallyPrecedes(vb) }
        if a.beta != b.beta { return a.beta }
        let (ka, kb) = (buildKey(a.build), buildKey(b.build))
        if ka != kb { return ka < kb }
        return a.path > b.path
    }

    /// `27C5050a` -> (27, "C", 5050, "a"); anything else sorts by its text after every well-formed build.
    static func buildKey(_ build: String) -> BuildKey {
        guard let match = build.wholeMatch(of: /([0-9]+)([A-Z])([0-9]+)([a-z]?)/),
              let major = Int(match.1), let number = Int(match.3) else {
            return BuildKey(major: Int.max, train: "", number: 0, suffix: build)
        }
        return BuildKey(major: major, train: String(match.2), number: number, suffix: String(match.4))
    }

    struct BuildKey: Comparable {
        var major: Int
        var train: String
        var number: Int
        var suffix: String

        static func < (a: Self, b: Self) -> Bool {
            (a.major, a.train, a.number, a.suffix) < (b.major, b.train, b.number, b.suffix)
        }
    }
}
