import Darwin
import Foundation
import PercolatorProtocol

/// What a project can't work without (#1734): the paths its `worktrees.setup` copies or links into new worktrees, and files
/// named `.env` or `.env.*`. Cleanup never deletes one, whichever rule matches it. THE check: the sweeper's plan and its
/// delete ask `isNeeded`, a write of rules asks `refusal`. In doubt, a path is needed.
struct NeededPaths: Sendable, Equatable {
    /// One `copy` or `link` entry.
    fileprivate struct Entry: Sendable, Equatable {
        var key: ProjectSettingKey
        var components: [String]
        /// A plain path (every `link`, and a `copy` without a wildcard), else a git glob where `**` spans folders.
        var isLiteral: Bool
    }

    private let entries: [Entry]

    /// `.env` files only.
    static let environmentFiles = NeededPaths(copy: [], link: [])

    /// An entry setup itself refuses copies and links nothing, so it protects nothing.
    init(copy: [String], link: [String]) {
        func read(_ list: [String], _ key: ProjectSettingKey) -> [Entry] {
            list.filter { WorktreeSetupFiles.refusal(of: $0) == nil }.map { text in
                Entry(
                    key: key, components: text.split(separator: "/").map(String.init).filter { $0 != "." },
                    isLiteral: key == .setupLink || !Self.hasWildcard(text))
            }
        }
        entries = read(copy, .setupCopy) + read(link, .setupLink)
    }

    init(_ setup: ResolvedWorktreeSetup) { self.init(copy: setup.copy, link: setup.link) }

    /// `.env` or `.env.*`, whatever the case: a case-insensitive volume opens `.ENV` as `.env`.
    static func isEnvironmentFile(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == ".env" || name.hasPrefix(".env.")
    }

    // MARK: A path

    /// Whether `relative`, a path of the checkout `root` (canonical), is itself an `.env` file, or is on a list, inside something
    /// on one, or a folder holding something on one. Blocking: reads the folder's tree when an entry may lie in it.
    func isNeeded(_ relative: String, in root: URL, caseInsensitive: Bool) -> Bool {
        let path = relative.split(separator: "/").map(String.init)
        if path.last.map(Self.isEnvironmentFile) ?? true { return true }
        return entries.contains { entry in
            var states = entry.start
            for name in path {
                states = entry.step(states, name, caseInsensitive: caseInsensitive)
                if states.contains(entry.components.count) { return true }
            }
            let folder = root.path + "/" + relative
            if !states.isEmpty, Self.holds(entry, states, in: folder, caseInsensitive: caseInsensitive) { return true }
            // An entry that is, or passes through, a link: every link on the way and what they lead to inside the checkout.
            guard entry.isLiteral else { return false }
            let way = Self.followed(entry.components, from: root.path)
            if way.links.contains(where: { Confinement.isInside($0, folder, caseInsensitive: caseInsensitive) }) { return true }
            guard let target = way.target else { return false }
            return Confinement.isInside(target, root.path, caseInsensitive: caseInsensitive)
                && !Confinement.isInside(root.path, target, caseInsensitive: caseInsensitive)
                && (Confinement.isInside(target, folder, caseInsensitive: caseInsensitive)
                    || Confinement.isInside(folder, target, caseInsensitive: caseInsensitive))
        }
    }

    /// Where `components` lead from the canonical folder `root`: each link crossed, by its own path, and the end; no end when
    /// something on the way is missing or the links go round in circles.
    private static func followed(_ components: [String], from root: String) -> (links: [String], target: String?) {
        var links: [String] = []
        var place = root.split(separator: "/").map(String.init)
        var ahead = Array(components.reversed())
        while let name = ahead.popLast() {
            if name == "." { continue }
            if name == ".." {
                _ = place.popLast()
                continue
            }
            let path = "/" + (place + [name]).joined(separator: "/")
            var info = stat()
            guard lstat(path, &info) == 0 else { return (links, nil) }
            guard info.st_mode & S_IFMT == S_IFLNK else {
                place.append(name)
                continue
            }
            links.append(path)
            guard links.count <= Int(MAXSYMLINKS), let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else {
                return (links, nil)
            }
            if destination.hasPrefix("/") { place = [] }
            ahead += destination.split(separator: "/").reversed().map(String.init)
        }
        return (links, "/" + place.joined(separator: "/"))
    }

    /// Whether anything under `folder` completes `entry` from `states`. Never through a link; a folder that can't be read may
    /// hold it.
    private static func holds(_ entry: Entry, _ states: Set<Int>, in folder: String, caseInsensitive: Bool) -> Bool {
        var info = stat()
        guard lstat(folder, &info) == 0 else { return errno != ENOENT && errno != ENOTDIR }
        guard info.st_mode & S_IFMT == S_IFDIR else { return false }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return true }
        return names.contains { name in
            let next = entry.step(states, name, caseInsensitive: caseInsensitive)
            if next.contains(entry.components.count) { return true }
            return !next.isEmpty && holds(entry, next, in: folder + "/" + name, caseInsensitive: caseInsensitive)
        }
    }

    // MARK: A rule

    /// Why a rule list can't be written: its first rule that names what the project needs, so that it could never delete a
    /// match. Nil for a broader glob that merely happens to match some (those are skipped when it runs).
    func refusal(of rules: [DisposableRule], caseInsensitive: Bool) -> String? {
        for (index, rule) in rules.enumerated() {
            guard case .success(let glob) = rule.check(), let reason = refusal(of: glob, caseInsensitive: caseInsensitive) else { continue }
            return "rule \(index + 1) \"\(rule.glob)\" \(reason)"
        }
        return nil
    }

    private func refusal(of glob: [String], caseInsensitive: Bool) -> String? {
        // `.env.*` names nothing else either; `.env*` is broader (`.envrc`).
        if let name = glob.last, Self.isEnvironmentFile(Self.unescaped(name)) { return "names .env files, which cleanup never deletes" }
        for entry in entries {
            var states = entry.start
            for component in glob {
                states = entry.step(states, rule: component, caseInsensitive: caseInsensitive)
                if states.contains(entry.components.count) {
                    return "names what \(entry.key.rawValue) lists (\"\(entry.components.joined(separator: "/"))\"), which cleanup never deletes"
                }
            }
            if glob.count < entry.components.count, !glob.contains(where: Self.hasWildcard),
               zip(glob, entry.components).allSatisfy({ URL.pathsMatch($0, $1, caseInsensitive: caseInsensitive) }) {
                return "names a folder holding what \(entry.key.rawValue) lists (\"\(entry.components.joined(separator: "/"))\"), which cleanup never deletes"
            }
        }
        return nil
    }

    // MARK: Matching

    fileprivate static func hasWildcard(_ text: String) -> Bool { text.contains { "*?[\\".contains($0) } }

    private static func unescaped(_ component: String) -> String {
        var out = ""
        var escaped = false
        for character in component {
            if character == "\\", !escaped {
                escaped = true
            } else {
                escaped = false
                out.append(character)
            }
        }
        return out
    }

    /// As git's pathspec does (a leading `.` is no exception), and ignoring case when the volume does.
    fileprivate static func matches(_ pattern: String, _ name: String, caseInsensitive: Bool) -> Bool {
        let pattern = pattern.precomposedStringWithCanonicalMapping, name = name.precomposedStringWithCanonicalMapping
        if fnmatch(pattern, name, 0) == 0 { return true }
        return caseInsensitive && fnmatch(pattern.lowercased(), name.lowercased(), 0) == 0
    }
}

/// An entry read one path component at a time: a state is how many of its components the names so far matched, all of them
/// (`components.count`) when they name something on the list.
private extension NeededPaths.Entry {
    var start: Set<Int> { skippingSpans([0]) }

    /// `**` also matches no folder at all.
    private func skippingSpans(_ states: Set<Int>) -> Set<Int> {
        guard !isLiteral else { return states }
        var states = states
        for index in components.indices where components[index] == "**" && states.contains(index) { states.insert(index + 1) }
        return states
    }

    private func step(_ states: Set<Int>, where matches: (String) -> Bool) -> Set<Int> {
        var next = Set<Int>()
        for state in states where state < components.count {
            if !isLiteral, components[state] == "**" { next.insert(state) } else if matches(components[state]) { next.insert(state + 1) }
        }
        return skippingSpans(next)
    }

    func step(_ states: Set<Int>, _ name: String, caseInsensitive: Bool) -> Set<Int> {
        step(states) { component in
            isLiteral ? URL.pathsMatch(component, name, caseInsensitive: caseInsensitive)
                : NeededPaths.matches(component, name, caseInsensitive: caseInsensitive)
        }
    }

    /// `component` of a rule's glob: a plain name as a path's, a pattern only when the entry says the same.
    func step(_ states: Set<Int>, rule component: String, caseInsensitive: Bool) -> Set<Int> {
        guard NeededPaths.hasWildcard(component) else { return step(states, component, caseInsensitive: caseInsensitive) }
        return step(states) { !isLiteral && $0 == component }
    }
}
