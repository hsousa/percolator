import Darwin
import Foundation
import SlotsClient

// ADR 0031: which Xcodes are installed (`xcslot xcode list`) and what the shims do with a checkout's `.xcode-version`
// (parse and match: `SlotsClient`).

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
