import Darwin
import Foundation
import SlotsClient

// ADR 0031: which Xcodes are installed (`xcslot xcode list`) and which one a checkout's `.xcode-version` asks the shims for.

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

    static func trimmed(_ components: [Int]) -> [Int] {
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

/// Reads Xcode bundles from disk (plists only, never runs a tool) and merges what Spotlight and the folder scan found.
public enum XcodeInventory {
    public static let bundleIdentifier = "com.apple.dt.Xcode"

    /// `<app>`'s Xcode facts; nil when it isn't an Xcode or its version can't be read.
    public static func read(app path: String) -> InstalledXcode? {
        let contents = path + "/Contents/"
        guard let info = plist(contents + "Info.plist"), info["CFBundleIdentifier"] as? String == bundleIdentifier else { return nil }
        let version = plist(contents + "version.plist")
        guard let short = (version?["CFBundleShortVersionString"] ?? info["CFBundleShortVersionString"]) as? String,
              !short.isEmpty else { return nil }
        let build = (version?["ProductBuildVersion"] as? String) ?? ""
        let name = (path as NSString).lastPathComponent
        return InstalledXcode(path: path, version: short, build: build, beta: isBeta(build: build, name: name), betaNumber: betaNumber(name: name))
    }

    /// Apple's prerelease builds end in a lowercase letter (`27C5050a`); a renamed bundle may say so in its name.
    static func isBeta(build: String, name: String) -> Bool {
        build.last?.isLowercase == true || name.lowercased().contains("beta")
    }

    /// `Xcode-27.3-beta-2.app`, `Xcode_27.3_Beta_2.app`, `Xcode-27.3.0-Beta.2.app` -> 2.
    static func betaNumber(name: String) -> Int? {
        name.firstMatch(of: /(?i:beta)[ ._-]*([0-9]+)/).flatMap { Int($0.1) }
    }

    /// Every distinct Xcode among `candidates` (bundle paths: Spotlight's, then each folder's `*.app`), by canonical
    /// path, newest first, flagged with `selected`/`active` (developer dirs or bundle paths).
    public static func list(
        candidates: [String], selected: String?, active: String?, read: (String) -> InstalledXcode? = read(app:)
    ) -> [InstalledXcode] {
        var seen = Set<String>()
        var xcodes: [InstalledXcode] = []
        let selectedApp = selected.flatMap(appPath(developerDir:)), activeApp = active.flatMap(appPath(developerDir:))
        for candidate in candidates {
            let path = canonical(candidate)
            guard seen.insert(path).inserted, var xcode = read(path) else { continue }
            xcode.path = path
            xcode.selected = path == selectedApp
            xcode.active = path == activeApp
            xcodes.append(xcode)
        }
        return xcodes.sorted { XcodeOrder.older($1, $0) }
    }

    /// The `.app` a `DEVELOPER_DIR` or `xcode-select -p` names (`…/X.app/Contents/Developer` or `…/X.app`), canonical;
    /// nil for anything outside an app bundle (Command Line Tools).
    public static func appPath(developerDir: String) -> String? {
        var path = developerDir
        while path.hasSuffix("/"), path.count > 1 { path.removeLast() }
        if path.hasSuffix("/Contents/Developer") { path = String(path.dropLast("/Contents/Developer".count)) }
        return path.hasSuffix(".app") ? canonical(path) : nil
    }

    /// `*.app` directly inside `folder` (sorted), none when it can't be listed.
    public static func apps(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasSuffix(".app") }.sorted()
            .map { (folder as NSString).appendingPathComponent($0) }
    }

    static func canonical(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func plist(_ path: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}

/// The shims' Xcode (ADR 0031): explicit `DEVELOPER_DIR` > the checkout's `.xcode-version` > `xcode-select`. Fails open:
/// an Xcode the file names that isn't installed leaves the default plus one note, never a failure.
public enum XcodeShimChoice {
    public enum File: Equatable, Sendable {
        case none
        case unreadable
        case contents(String)
    }

    public struct Outcome: Equatable, Sendable {
        /// Set as the run's `DEVELOPER_DIR`; nil = leave the environment as it is.
        public var developerDir: String?
        /// One stderr line.
        public var note: String?
    }

    public static let variable = "DEVELOPER_DIR"

    /// `xcodes` is asked only when a file has to be matched.
    public static func resolve(environment: [String: String], file: () -> File, xcodes: () -> [InstalledXcode]) -> Outcome {
        if let explicit = environment[variable], !explicit.isEmpty { return Outcome() }
        guard case .contents(let text) = file() else { return Outcome() }
        let installed = xcodes()
        let fallback = installed.first(where: \.selected).map { describe($0) } ?? "the default Xcode"
        guard let want = XcodeVersionFile.parse(text) else {
            let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            return Outcome(note: "xcslot: .xcode-version '\(line.trimmingCharacters(in: .whitespaces))' is not a version or build; using \(fallback)")
        }
        guard let xcode = XcodeVersionFile.match(want, in: installed) else {
            return Outcome(note: "xcslot: .xcode-version wants \(want.text), not installed; using \(fallback)")
        }
        return Outcome(developerDir: xcode.developerDir)
    }

    /// `27.2`, `27.3 beta 2` (`beta` when its number is unknown).
    public static func describe(_ xcode: InstalledXcode) -> String {
        guard xcode.beta else { return xcode.version }
        return xcode.version + " beta" + (xcode.betaNumber.map { " \($0)" } ?? "")
    }
}
