import CryptoKit
import Foundation
import os
import PercolatorProtocol

/// One run of the checks that passed in this queue (#1603, ADR 0064).
struct MergeQueuePass: Codable, Sendable, Equatable {
    /// Hash of everything the result depends on, as far as Percolator can see (`MergeQueue.passKey`).
    var key: String
    /// The base the command was told the work had passed on, on the submitter's word (`PERCOLATOR_QUEUE_VERIFIED_BASE`): it
    /// may have checked only what came since. nil: a whole run.
    var claimedBase: String?
    /// When the run began.
    var at: Date
}

/// The passes a project's queue remembers. Whatever can't be read, or may be stale, is no pass: the checks run.
struct MergeQueuePasses: Codable, Sendable, Equatable {
    /// Bounds what Percolator can't see change on the Mac (a tool's update).
    static let lifetime: TimeInterval = 86_400
    static let limit = 50

    private(set) var list: [MergeQueuePass] = []

    init() {}

    private enum CodingKeys: CodingKey { case list }

    /// Never throws: an unreadable list must not make the queue's record (its pause, its approval) unreadable.
    init(from decoder: any Decoder) {
        list = (try? decoder.container(keyedBy: CodingKeys.self).decode([MergeQueuePass].self, forKey: .list)) ?? []
    }

    /// The pass that covers a run that would be told `claimedBase`. `base`: what the work sits on now; a claim of that very
    /// base is the queue's own (stored with a push), and says no less than any other.
    func pass(for key: String, claimedBase: String?, base: String, at now: Date) -> MergeQueuePass? {
        list.last { pass in
            pass.key == key && Self.isFresh(pass, at: now)
                && (pass.claimedBase == nil || pass.claimedBase == claimedBase || claimedBase == base)
        }
    }

    mutating func add(_ pass: MergeQueuePass, now: Date) {
        list.removeAll { !Self.isFresh($0, at: now) || $0 == pass }
        list.append(pass)
        list.removeFirst(max(0, list.count - Self.limit))
    }

    mutating func forget(_ key: String) { list.removeAll { $0.key == key } }

    /// One from the future: the clock was set back, so its age is unknown.
    private static func isFresh(_ pass: MergeQueuePass, at now: Date) -> Bool {
        pass.at <= now && now.timeIntervalSince(pass.at) < lifetime
    }
}

extension MergeQueue {
    /// What a run of `command` on `head` depends on: the command, the base commit, the commits on top (`commitContents`) and
    /// the surroundings (`queueSurroundings`; `environment`: the command's). nil: something couldn't be read, so nothing is
    /// remembered or skipped.
    func passKey(
        _ command: String, base: String, head: String, environment: [String: String], checkout: URL, project: Project
    ) async -> String? {
        guard let commits = try? await worktrees.commitContents(from: base, to: head, in: checkout),
              let surroundings = await manager.queueSurroundings(environment, project: project) else { return nil }
        return Self.hash([command, base, commits] + surroundings)
    }

    /// Lengths before the parts: no two lists run together into the same text.
    private static func hash(_ parts: [String]) -> String {
        var hasher = SHA256()
        for part in parts {
            hasher.update(data: Data("\(part.utf8.count):".utf8))
            hasher.update(data: Data(part.utf8))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func remember(_ pass: MergeQueuePass, in id: ProjectID) throws {
        try change(id) { [now = now()] record, _ in
            var passes = record.passes ?? MergeQueuePasses()
            passes.add(pass, now: now)
            record.passes = passes
        }
    }

    // MARK: The command's own folder

    /// The project's folder for the verify command's own results (`PERCOLATOR_QUEUE_CACHE`), beside the worktree: a reset
    /// or replaced worktree doesn't touch it.
    func cache(_ id: ProjectID) -> URL { folder(id).appending(path: "cache", directoryHint: .isDirectory) }

    /// The folder's path, made when missing; empty when it can't be.
    func preparedCache(_ id: ProjectID) async -> String {
        let folder = cache(id)
        return await BlockingIO.runToCompletion {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                return folder.path
            } catch {
                Self.logger.error("No folder for the verify command's results: \(String(describing: error), privacy: .public)")
                return ""
            }
        }
    }

    /// Deletes the folder; whether something was deleted. Only while no command runs. Moved away first: a deletion cut short
    /// never leaves a command half of its files, and the next one finishes it.
    func deleteCache(_ id: ProjectID) async -> Bool {
        let folder = cache(id)
        return await BlockingIO.runToCompletion {
            let manager = FileManager.default
            let parent = folder.deletingLastPathComponent()
            try? manager.moveItem(at: folder, to: parent.appending(path: "\(Self.deletedCache)\(UUID().uuidString)"))
            var isDeleted = false
            for name in (try? manager.contentsOfDirectory(atPath: parent.path)) ?? [] where name.hasPrefix(Self.deletedCache) {
                let old = parent.appending(path: name)
                if (try? manager.removeItem(at: old)) == nil {
                    // Folders a tool made read-only (Go's module cache).
                    for case let inner as String in manager.enumerator(atPath: old.path) ?? .init() {
                        let path = old.path + "/" + inner
                        var info = stat()
                        if lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR { chmod(path, 0o700) }
                    }
                    guard (try? manager.removeItem(at: old)) != nil else { continue }
                }
                isDeleted = true
            }
            return isDeleted
        }
    }

    private static let deletedCache = "deleted-cache-"
}

extension WorktreeService {
    /// The commits of `base..head`, parents first, as git stores them, without what every rebase changes: ids (parents are
    /// told by their place), commit dates, and the text of a signature (that there is one stays).
    func commitContents(from base: String, to head: String, in worktree: URL) async throws -> String {
        let output = try await read(
            [
                "log", "-z", "--reverse", "--topo-order", "--no-patch", "--no-show-signature", "--no-notes", "--no-color", "--no-decorate",
                "--format=raw", "\(base)..\(head)", "--",
            ],
            in: worktree)
        return Self.comparable(commits: output)
    }

    static func comparable(commits output: String) -> String {
        var places: [Substring: Int] = [:]
        return output.split(separator: "\0").map { commit in
            var isHeader = true
            var lines: [String] = []
            for line in commit.split(separator: "\n", omittingEmptySubsequences: false) {
                guard isHeader else {
                    lines.append(String(line))
                    continue
                }
                if line.isEmpty { isHeader = false }
                let field = line.prefix { $0 != " " }, value = line.dropFirst(field.count + 1)
                switch field {
                case "commit": places[value.prefix { $0 != " " }] = places.count
                case "parent": lines.append("parent \(places[value].map(String.init) ?? String(value))")
                // `<name> <mail> <seconds> <zone>`
                case "committer": lines.append(line.split(separator: " ", omittingEmptySubsequences: false).dropLast(2).joined(separator: " "))
                // The signature's own lines start with a space.
                case "": if line.isEmpty { lines.append("") }
                default: lines.append(String(line))
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\0")
    }

    /// Whether `worktree` has `commit` checked out with every tracked file as it is there.
    func isExactly(_ commit: String, in worktree: URL) async throws -> Bool {
        guard try await headCommit(of: worktree) == commit else { return false }
        return try await read(["status", "--porcelain", "--untracked-files=no", "--ignore-submodules=none"], in: worktree).isEmpty
    }
}

extension SessionManager {
    /// What a verify command started with `environment` depends on beside the work, as text to compare: macOS, the Xcodes,
    /// the environment, which build output its worktree keeps, the services its simulators run, and the worktree setup with the files it brings from the
    /// project folder. What is left out (other tools' versions, what is inside a linked folder) is why a pass expires. nil:
    /// the project's files couldn't be listed.
    func queueSurroundings(_ environment: [String: String], project: Project) async -> [String]? {
        let config = await configs.config(for: project)
        let setup = config.worktreeSetup
        let root = URL(fileURLWithPath: project.path, isDirectory: true)
        let loader = configs.loader
        // The refused ones are never copied (`copyAndLink`).
        let globs = setup.copy.filter { WorktreeSetupFiles.refusal(of: $0) == nil }
        guard let copied = try? await worktrees.ignoredFiles(repository: root, globs: globs) else { return nil }
        return await BlockingIO.runToCompletion {
            var parts = [ProcessInfo.processInfo.operatingSystemVersionString]
            parts += QueueSurroundings.xcodes(chosen: environment["DEVELOPER_DIR"])
            parts += QueueSurroundings.comparable(environment)
            // Whatever the project sets itself counts, also under a name a shell uses.
            parts += ["env"] + config.env.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
            parts += ["setup", setup.command ?? "", "\(setup.withheldCommand)"] + ["copy"] + setup.copy + ["link"] + setup.link
            parts += ["wipe"] + config.worktreeReuse.wipe
            // What its simulators run beside the commits' own shared file and entitlements (#1608).
            let layers = loader.readLayers(repositoryRoot: root)
            for (name, layer) in [("global", layers.global), ("local", layers.local)] {
                parts += ["simulators", name] + (layer?.simulators?.services ?? [:]).sorted { $0.key < $1.key }.flatMap { [$0.key, "\($0.value)"] }
            }
            parts += (copied.sorted() + setup.link).map { QueueSurroundings.identity(of: root.appending(path: $0)) }
            return parts
        }
    }
}

/// Reads for `queueSurroundings`. Blocking.
enum QueueSurroundings {
    /// Variables that name one shell, login or position: they differ in every captured shell, so with them no pass would
    /// outlive a restart. Exact names only; anything else that differs runs the checks.
    private static let transient: Set<String> = [
        "_", "SHLVL", "PWD", "OLDPWD", "SSH_AUTH_SOCK", "SSH_AGENT_PID", "SECURITYSESSIONID", "LaunchInstanceID",
        "TERM_SESSION_ID", "ITERM_SESSION_ID", "POSH_SESSION_ID", "STARSHIP_SESSION_KEY", "__MISE_SESSION",
        // Part of the run, not of what it depends on (the key has the base and the head's commits).
        "PERCOLATOR_QUEUE_BASE", "PERCOLATOR_QUEUE_HEAD", "PERCOLATOR_QUEUE_VERIFIED_BASE", "PERCOLATOR_QUEUE_CACHE",
    ]

    static func comparable(_ environment: [String: String]) -> [String] {
        environment.filter { !transient.contains($0.key) }.sorted { $0.key < $1.key }.flatMap { [$0.key, $0.value] }
    }

    /// The developer tools a command gets (`chosen`, else the Mac's) and the Xcodes installed, since a `.xcode-version` may
    /// pick another. The Command Line Tools have no `version.plist`, so the compiler itself is looked at too.
    static func xcodes(chosen: String?, applications: String = "/Applications") -> [String] {
        let manager = FileManager.default
        let selected = chosen ?? (try? manager.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
        let installed = ((try? manager.contentsOfDirectory(atPath: applications)) ?? []).filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }.sorted()
        var parts = ["xcode", selected]
        if !selected.isEmpty {
            let folder = URL(fileURLWithPath: selected, isDirectory: true)
            parts += [folder.deletingLastPathComponent().appending(path: "version.plist"), folder.appending(path: "usr/bin/clang")].map(identity)
        }
        for name in installed { parts += [name, identity(of: URL(fileURLWithPath: "\(applications)/\(name)/Contents/version.plist"))] }
        return parts
    }

    /// Path, inode, size and modification time of what `file` leads to: another whenever it was written or replaced.
    static func identity(of file: URL) -> String {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return "\(file.path) missing" }
        return "\(file.path) \(info.st_ino) \(info.st_size) \(info.st_mode) \(info.st_mtimespec.tv_sec).\(info.st_mtimespec.tv_nsec)"
    }
}
