import Darwin
import Foundation
import PercolatorProtocol
import os

/// Applies a project's `disk.disposable` rules (#801, ADR 0017) to one checkout. A match is deleted only when it was
/// reached without following a symbolic link, git reports it ignored (`check-ignore`: never a tracked path, nor a folder
/// holding one) and `ls-files` lists nothing tracked in it, it holds no checkout (`.git` outside
/// SwiftPM's dependency clones, or a `protected` path inside it), the project doesn't need it (`NeededPaths`, #1734), retention gives it up, and it holds no `.running` marker with a live pid. Blocking file work runs on `BlockingIO`.
struct DisposableSweeper: Sendable {
    private static let logger = Logger(subsystem: "dev.percolator.daemon", category: "disk")
    /// Marker a long-running writer outside xcslot puts in its folder: its first line is a pid.
    static let runningMarker = ".running"
    static let gitTimeout = Duration.seconds(30)
    /// Percolator's own files at a checkout's top (the person's settings layer, the imported icon): never disposable,
    /// whatever a repo's rule says.
    static let reservedNames: Set<String> = [ConfigLoader.repositoryFileName, ConfigLoader.localFileName, ".percolator"]

    var git = Git()
    /// The manager's clock: retention's "older than D days" is measured from it.
    var now: @Sendable () -> Date

    /// One path a rule matched: relative to the checkout, with its own (not a link target's) mtime.
    struct Match: Sendable, Equatable {
        var relative: String
        var modified: Date
    }

    /// What a sweep would do in one checkout.
    struct Plan: Sendable {
        /// The checkout's canonical path.
        var root: URL
        /// What it would delete (relative, sorted).
        var targets: [String] = []
        /// A built-in rule matched something git doesn't ignore, which therefore stays (#1044).
        var vmResultsNotIgnored = false
        /// Ignored matches that stay because the project needs them (#1734), whatever retention says (relative, sorted).
        var needed: [String] = []
        /// What `needed` was judged by, for `delete` to ask again.
        var needs = NeededPaths.environmentFiles
        var caseInsensitive = true
        /// Git couldn't say what it ignores or tracks: nothing goes, and an empty `needed` means nothing.
        var gitFailed = false
    }

    /// Deletes what `rules` give up in `checkout`; returns the deleted relative paths (sorted). Never throws: a git failure
    /// deletes nothing in this checkout. `protected`: canonical paths of other checkouts and project roots, never deleted
    /// with a match that holds them.
    @discardableResult
    func sweep(checkout: URL, rules: [DisposableRule], protected: [String] = [], needs: NeededPaths) async -> [String] {
        let plan = await plan(checkout: checkout, rules: rules, protected: protected, needs: needs)
        guard !plan.targets.isEmpty else { return [] }
        return await BlockingIO.runToCompletion {
            plan.targets.filter { Self.delete($0, of: plan) }
        }
    }

    /// What a sweep would delete in `checkout` now. Deletes nothing. `ignoringRetention` (#804, an idle held slot's build output): every eligible match, whatever `keep` and
    /// `olderThanDays` say.
    func plan(
        checkout: URL, rules: [DisposableRule], protected: [String] = [], needs: NeededPaths, ignoringRetention: Bool = false
    ) async -> Plan {
        let patterns = rules.compactMap { rule -> (rule: DisposableRule, components: [String])? in
            guard case .success(let components) = rule.check() else { return nil }
            return (rule, components)
        }
        let root = await BlockingIO.runToCompletion { checkout.canonicalized }
        guard !patterns.isEmpty else { return Plan(root: root) }
        let perRule = await BlockingIO.runToCompletion {
            patterns.map { Self.matches(of: $0.components, in: root) }
        }
        let candidates = Set(perRule.flatMap { $0.map(\.relative) }).sorted()
        guard !candidates.isEmpty else { return Plan(root: root) }
        guard let ignored = await ignored(candidates, in: root) else { return Plan(root: root, gitFailed: true) }
        // Only when retention would have given one up: more of them than it keeps.
        let vmResultsNotIgnored = zip(patterns, perRule).contains { pattern, matches in
            pattern.rule.builtIn && matches.count > (pattern.rule.keep ?? 0) && matches.contains { !ignored.contains($0.relative) }
        }
        let nothing = Plan(root: root, vmResultsNotIgnored: vmResultsNotIgnored)
        // Only what git ignores goes on to `ls-files` (a broad glob can match thousands of paths: keep argv short).
        let ignoredCandidates = candidates.filter(ignored.contains)
        guard !ignoredCandidates.isEmpty else { return nothing }
        guard let tracked = await tracked(ignoredCandidates, in: root) else {
            return Plan(root: root, vmResultsNotIgnored: vmResultsNotIgnored, gitFailed: true)
        }
        let caseInsensitive = await BlockingIO.runToCompletion { root.isOnCaseInsensitiveVolume }
        func inside(_ path: String, _ folder: String) -> Bool { Confinement.isInside(path, folder, caseInsensitive: caseInsensitive) }
        // Other checkouts strictly inside this one: a match holding one, or inside one (its own index decides there), stays.
        let nested = protected.filter { inside($0, root.path) && !inside(root.path, $0) }
        let deletable = ignoredCandidates.filter { relative in
            let absolute = root.path + "/" + relative
            return !tracked.contains { inside($0, relative) }
                && !nested.contains { inside($0, absolute) || inside(absolute, $0) }
                && !Self.reservedNames.contains(String(relative.split(separator: "/")[0]))
        }
        let needed = await BlockingIO.runToCompletion {
            deletable.filter { needs.isNeeded($0, in: root, caseInsensitive: caseInsensitive) }
        }
        let eligible = Set(deletable).subtracting(needed)
        let cutoffNow = now()
        var kept = Set<String>()
        var builtInKept = Set<String>()
        var doomed = Set<String>()
        var projectDoomed = Set<String>()
        for (index, matches) in perRule.enumerated() {
            let rule = patterns[index].rule
            let ordered = matches.filter { eligible.contains($0.relative) }
                .sorted { ($0.modified, $1.relative) > ($1.modified, $0.relative) }
            for (rank, match) in ordered.enumerated() {
                let beyondKeep = rank >= (rule.keep ?? 0)
                let oldEnough = rule.olderThanDays.map { match.modified < cutoffNow.addingTimeInterval(-Double($0) * 86_400) } ?? true
                if ignoringRetention || (beyondKeep && oldEnough) {
                    doomed.insert(match.relative)
                    if !rule.builtIn { projectDoomed.insert(match.relative) }
                } else if rule.builtIn {
                    builtInKept.insert(match.relative)
                } else {
                    kept.insert(match.relative)
                }
            }
        }
        // A built-in rule's keep never holds back what a project rule gives up: that path, or a folder holding it.
        kept.formUnion(builtInKept.filter { path in !projectDoomed.contains { inside(path, $0) } })
        kept.formUnion(needed)
        // Kept by any rule wins: a path is never deleted when it, or anything inside it, is what another rule keeps.
        var plan = nothing
        plan.needed = needed
        plan.needs = needs
        plan.caseInsensitive = caseInsensitive
        plan.targets = doomed.filter { folder in !kept.contains { inside($0, folder) } }.sorted()
        return plan
    }

    /// The targets no other target holds (relative or absolute, whole components): what to measure so nested matches
    /// count once. Deletion still tries every target: an outer one the delete-time checks keep leaves its inner ones to go.
    static func outermost(_ targets: [String], caseInsensitive: Bool) -> [String] {
        func components(_ path: String) -> [String] {
            path.split(separator: "/").map { caseInsensitive ? $0.lowercased() : String($0) }
        }
        // Component order puts a folder right before everything inside it: one pass against the last kept target.
        let ordered = targets.map { ($0, components($0)) }.sorted { $0.1.lexicographicallyPrecedes($1.1) }
        var kept: [(path: String, components: [String])] = []
        for (path, parts) in ordered {
            if let last = kept.last, parts.count >= last.components.count, Array(parts.prefix(last.components.count)) == last.components {
                continue
            }
            kept.append((path, parts))
        }
        return kept.map(\.path)
    }

    // MARK: Matching

    /// Matches of `components` under `root`, one directory level per component, never through a symbolic link nor into
    /// another checkout (a folder holding `.git`); a match that is itself a link or named `.git` is left out.
    static func matches(of components: [String], in root: URL) -> [Match] {
        var frontier = [""]
        for (depth, pattern) in components.enumerated() {
            let last = depth == components.count - 1
            var next: [String] = []
            for parent in frontier {
                let directory = parent.isEmpty ? root.path : root.path + "/" + parent
                if !parent.isEmpty, lstatInfo(directory + "/.git") != nil { continue }
                guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { continue }
                for name in names.sorted() where name != ".git" && fnmatch(pattern, name, FNM_PERIOD) == 0 {
                    let relative = parent.isEmpty ? name : parent + "/" + name
                    guard let info = lstatInfo(root.path + "/" + relative), (info.st_mode & S_IFMT) != S_IFLNK else { continue }
                    if last || (info.st_mode & S_IFMT) == S_IFDIR { next.append(relative) }
                }
            }
            frontier = next
        }
        return frontier.compactMap { relative in
            lstatInfo(root.path + "/" + relative).map { Match(relative: relative, modified: modified($0)) }
        }
    }

    private static func lstatInfo(_ path: String) -> stat? {
        var info = stat()
        return lstat(path, &info) == 0 ? info : nil
    }

    private static func modified(_ info: stat) -> Date {
        Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1_000_000_000)
    }

    // MARK: Git

    /// The candidates git ignores; nil when git failed (nothing is deleted).
    private func ignored(_ candidates: [String], in root: URL) async -> Set<String>? {
        do {
            let output = try await git.run(
                DiffComputer.readOnly + ["check-ignore", "--stdin", "-z"], in: root,
                input: Data(candidates.map { $0 + "\0" }.joined().utf8), timeout: Self.gitTimeout
            )
            return Set(output.split(separator: "\0").map(String.init))
        } catch let error as GitError where error.status == 1 {
            return []
        } catch {
            Self.logger.error("check-ignore failed in \(root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// Tracked files at or under the candidates (a belt to check-ignore's braces); nil when git failed.
    private func tracked(_ candidates: [String], in root: URL) async -> [String]? {
        do {
            let output = try await git.run(
                DiffComputer.readOnly + ["ls-files", "-z", "--"] + candidates.map { ":(literal)" + $0 }, in: root, timeout: Self.gitTimeout
            )
            return output.split(separator: "\0").map(String.init)
        } catch {
            Self.logger.error("ls-files failed in \(root.path, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    // MARK: Deletion

    /// Deletes `relative` unless a component on its way became a link since matching (an agent may swap a folder for one
    /// pointing outside), the project needs it by now, or it holds a checkout (`.git` anywhere in it) or a live `.running` marker anywhere in it. True
    /// when deleted. Residual race: a swap between this check and `removeItem` (which itself never follows links).
    static func delete(_ relative: String, of plan: Plan) -> Bool {
        let root = plan.root
        let path = root.path + "/" + relative
        guard reachedWithoutLinks(relative, in: root), let info = lstatInfo(path) else { return false }
        if (info.st_mode & S_IFMT) == S_IFDIR, holdsCheckoutOrLiveRun(path) { return false }
        guard !plan.needs.isNeeded(relative, in: root, caseInsensitive: plan.caseInsensitive) else { return false }
        do {
            try FileManager.default.removeItem(atPath: path)
            logger.info("Deleted disposable \(path, privacy: .public)")
            return true
        } catch {
            logger.error("Couldn't delete disposable \(path, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Every component of `relative` under `root` is there and no symbolic link; all but the last are folders.
    private static func reachedWithoutLinks(_ relative: String, in root: URL) -> Bool {
        let components = relative.split(separator: "/")
        var path = root.path
        for (index, component) in components.enumerated() {
            path += "/" + component
            guard let info = lstatInfo(path) else { return false }
            let kind = info.st_mode & S_IFMT
            if kind == S_IFLNK || (index < components.count - 1 && kind != S_IFDIR) { return false }
        }
        return true
    }

    /// Anything named `.git` in the tree but SwiftPM's own clones of dependencies, or a `.running` marker with a live pid
    /// (the enumerator never follows links).
    private static func holdsCheckoutOrLiveRun(_ folder: String) -> Bool {
        guard let entries = FileManager.default.enumerator(atPath: folder) else { return true }
        while let entry = entries.nextObject() as? String {
            let name = (entry as NSString).lastPathComponent
            if name == ".git", !isPackageDependency(entry, in: folder) { return true }
            if name == runningMarker, isRunning(markerAt: folder + "/" + entry) { return true }
        }
        return false
    }

    /// `entry` (a `.git`) lies in `<scratch>/checkouts/<package>/`, `<scratch>` being `folder` or inside it and holding
    /// SwiftPM's `workspace-state.json`: a clone it makes again (a submodule's `.git` too), nobody's checkout.
    private static func isPackageDependency(_ entry: String, in folder: String) -> Bool {
        let components = entry.split(separator: "/")
        return components.indices.contains { index in
            guard components[index] == "checkouts", index + 2 < components.count else { return false }
            let scratch = ([folder] + components[..<index].map(String.init)).joined(separator: "/")
            guard let info = lstatInfo(scratch + "/workspace-state.json") else { return false }
            return (info.st_mode & S_IFMT) == S_IFREG
        }
    }

    /// A regular `.running` file whose first line is the pid of a live process.
    static func isRunning(markerAt path: String) -> Bool {
        guard let info = lstatInfo(path), (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= 64,
              let text = FileManager.default.contents(atPath: path).flatMap({ String(data: $0, encoding: .utf8) }),
              let pid = Int32(text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""),
              pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }
}
