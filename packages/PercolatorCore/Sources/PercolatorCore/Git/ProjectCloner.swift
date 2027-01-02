import Foundation
import os
import PercolatorProtocol

private let logger = Logger(subsystem: "dev.percolator.daemon", category: "clone")

/// Clones repositories into new projects (#1726): THE way a repository gets onto the host, for `project.clone` and any
/// later caller. The address and the repository are untrusted and nobody is there to answer a question, so git runs without
/// a terminal, askpass or hooks, over a fixed list of transports; the host's own credential helpers and SSH keys sign in.
/// Each clone goes on whoever watches; `publish` gets every change. A clone that fails or is cancelled leaves nothing.
actor ProjectCloner {
    struct Options: Sendable {
        var git = URL(fileURLWithPath: "/usr/bin/git")
        /// The host's home (a temp folder in tests).
        var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        /// `GIT_ALLOW_PROTOCOL`: redirects and `insteadOf` can't leave it. Tests and UI-test daemons add `file`.
        var protocols = "https:http:ssh:git"
        var clock: any Clock<Duration> = ContinuousClock()
        /// How often git's progress is read.
        var poll: Duration = .milliseconds(250)
        /// A clone that says nothing and whose folder doesn't grow for this long has failed. There is no limit on the whole.
        var stall: Duration = .seconds(600)
        var registry = ProcessGroupRegistry.shared
        /// Replaces the host's global git config (`CloneTestConfig`).
        var globalConfig: URL?

        static func daemon(registry: ProcessGroupRegistry, testConfig: URL?) -> Options {
            var options = Options()
            options.registry = registry
            if let testConfig {
                options.globalConfig = testConfig
                options.protocols += ":file"
            }
            return options
        }
    }

    static let maxRunning = 4
    /// Ended clones kept for the clients that started them.
    static let maxEnded = 8

    private struct Entry {
        var clone: ProjectClone
        var process: ManagedProcess?
        var task: Task<Void, Never>?
        var isCancelled = false
        var hasStalled = false
    }

    private let options: Options
    private let environment: @Sendable () async -> [String: String]
    private let addProject: @Sendable (_ path: String, _ space: SpaceID?) async throws -> Project
    private let publish: @Sendable ([ProjectClone]) async -> Void
    /// Oldest first.
    private var entries: [Entry] = []
    /// Starts take turns: two at once would both find the same new folder empty.
    private var lastStart: Task<Void, Never>?
    private var lastPublish: Task<Void, Never>?
    private var isStopped = false

    init(
        options: Options = Options(), environment: @escaping @Sendable () async -> [String: String],
        addProject: @escaping @Sendable (_ path: String, _ space: SpaceID?) async throws -> Project,
        publish: @escaping @Sendable ([ProjectClone]) async -> Void
    ) {
        self.options = options
        self.environment = environment
        self.addProject = addProject
        self.publish = publish
    }

    var clones: [ProjectClone] { entries.map(\.clone) }
    var runningCount: Int { entries.count { $0.clone.isRunning } }

    // MARK: Requests

    /// Claims the destination and starts cloning; returns as git starts. Throws `invalidRequest` with the reason for an
    /// address that isn't a repository's and for a destination that is taken.
    func start(url: String, parent: String, name: String? = nil, space: SpaceID? = nil) async throws -> ProjectClone {
        let source: CloneSource
        do { source = try CloneSource(parsing: url) } catch { throw Self.refusal(error) }
        let previous = lastStart
        let start = Task {
            await previous?.value
            return try await self.begin(source, parent: parent, name: name ?? source.name, space: space)
        }
        lastStart = Task { _ = try? await start.value }
        return try await start.value
    }

    /// Stops a running clone and removes what it made, returning once it has; forgets an ended one. Nothing for one that is
    /// gone or already being added.
    func cancel(_ id: String) async {
        guard let index = index(of: id), entries[index].clone.phase != .adding else { return }
        guard entries[index].clone.isRunning else {
            entries.remove(at: index)
            await publishNow()
            return
        }
        entries[index].isCancelled = true
        let (process, task) = (entries[index].process, entries[index].task)
        await process?.terminate()
        await task?.value
    }

    /// Returns once the clone has ended: as it ended, or nil when it was cancelled or forgotten.
    func finished(_ id: String) async -> ProjectClone? {
        guard let index = index(of: id) else { return nil }
        await entries[index].task?.value
        return entries.first { $0.clone.id == id }?.clone
    }

    /// The daemon stops: no clone starts any more, git ends and a project being added is. What the clones made goes
    /// meanwhile: that can take long, so the rest of the shutdown never waits for it (`cleanedUp`).
    func stop() async {
        isStopped = true
        await lastStart?.value
        let running = entries.filter(\.clone.isRunning)
        await withTaskGroup(of: Void.self) { group in
            for entry in running {
                group.addTask {
                    if let process = entry.process { await process.terminate() } else if entry.clone.phase == .adding { await entry.task?.value }
                }
            }
        }
    }

    /// After `stop`: returns once the ended clones' files are gone.
    func cleanedUp() async {
        for entry in entries { await entry.task?.value }
        await lastPublish?.value
    }

    private static func refusal(_ error: CloneSource.Refusal) -> ProtocolError {
        switch error {
        case .notAnAddress: ProtocolError(code: .invalidRequest, message: "That isn't the address of a git repository")
        case .password: ProtocolError(code: .invalidRequest, message: "Percolator doesn't take passwords in an address. Remove it and use this host's own git sign-in.")
        }
    }

    // MARK: Cloning

    private static let stopped = ProtocolError(code: .internalError, message: "Percolator is stopping")

    private func begin(_ source: CloneSource, parent: String, name: String, space: SpaceID?) async throws -> ProjectClone {
        guard !isStopped else { throw Self.stopped }
        guard runningCount < Self.maxRunning else {
            throw ProtocolError(code: .invalidRequest, message: "\(Self.maxRunning) repositories are being cloned already. Wait for one to finish.")
        }
        let folder = try await claim(parent: parent, name: name)
        let environment = Self.gitEnvironment(await self.environment(), options: options)
        let path = folder.claim.url.path
        do {
            guard !isStopped else { throw Self.stopped }
            guard !isTaken(path) else { throw ProtocolError(code: .invalidRequest, message: "A repository is already being cloned to \(path)") }
            let process = try ManagedProcess.launch(
                ProcessConfiguration(
                    executable: options.git, arguments: Self.arguments(url: source.url, path: path), environment: environment,
                    // Not the destination's parent: git reads the config of the repository it stands in.
                    currentDirectory: URL(fileURLWithPath: "/"), newSession: true),
                registry: options.registry)
            process.closeInput()
            let clone = ProjectClone(id: UUID().uuidString.lowercased(), url: source.url, path: path, space: space)
            var entry = Entry(clone: clone, process: process)
            entry.task = Task { await self.run(clone.id, process: process, folder: folder) }
            entries.append(entry)
            trimEnded()
            await publishNow()
            return clone
        } catch {
            await BlockingIO.runToCompletion { folder.claim.release() }
            if let error = error as? ManagedProcessError {
                throw ProtocolError(code: .internalError, message: "git couldn't be started: \(error)")
            }
            throw error
        }
    }

    /// `ProjectDestination.claim` within `host.browse`'s deadline. One that comes through after it is given back.
    private func claim(parent: String, name: String) async throws -> ClonedFolder {
        let home = options.home
        let abandoned = OSAllocatedUnfairLock(initialState: false)
        do {
            return try await Deadline.run(seconds: HostBrowser.timeoutSeconds, timeoutMessage: HostBrowser.timeoutMessage) {
                let claim = try ProjectDestination(home: home).claim(parent: parent, name: name)
                guard !abandoned.withLock({ $0 }), let folder = ClonedFolder(claim) else {
                    claim.release()
                    throw ProtocolError(code: .internalError, message: HostBrowser.timeoutMessage)
                }
                return folder
            }
        } catch {
            abandoned.withLock { $0 = true }
            throw HostBrowser(home: home).explaining(error, path: parent, recentProjectPath: nil)
        }
    }

    /// A running clone's folder, or one inside it.
    private func isTaken(_ path: String) -> Bool {
        let components = HostBrowser.lowercasedComponents(path)
        return entries.contains { $0.clone.isRunning && components.starts(with: HostBrowser.lowercasedComponents($0.clone.path)) }
    }

    private func run(_ id: String, process: ManagedProcess, folder: ClonedFolder) async {
        let watch = Task { await self.watchProgress(of: id, process: process, folder: folder) }
        let exit = await process.waitForExit()
        watch.cancel()
        await watch.value
        guard let index = index(of: id) else { return }
        entries[index].process = nil
        let space = entries[index].clone.space
        var failure: ProjectCloneFailure
        if entries[index].isCancelled {
            failure = ProjectCloneFailure(kind: .other)
        } else if isStopped {
            failure = ProjectCloneFailure(kind: .interrupted)
        } else if entries[index].hasStalled {
            failure = ProjectCloneFailure(kind: .stalled)
        } else if exit == .exited(0) {
            update(id) { ($0.phase, $0.percent) = (.adding, nil) }
            await publishNow()
            do {
                let project = try await addProject(folder.claim.url.path, space)
                await end(id) { ($0.phase, $0.projectID) = (.finished, project.id) }
                return
            } catch {
                failure = ProjectCloneFailure(kind: .other, message: (error as? ProtocolError)?.message ?? error.localizedDescription)
            }
        } else {
            failure = CloneOutput.failure(in: process.stderrText)
        }
        // git removes its files itself when it can; a helper of its may still be writing.
        await process.terminate()
        if await !BlockingIO.runToCompletion({ folder.remove() }) {
            logger.error("Couldn't remove everything a failed clone left")
            failure.leftFiles = true
        }
        if self.index(of: id).map({ entries[$0].isCancelled }) == true, failure.leftFiles == nil {
            entries.removeAll { $0.clone.id == id }
            await publishNow()
            return
        }
        await end(id) { [failure] in ($0.phase, $0.percent, $0.failure) = (.failed, nil, failure) }
    }

    /// Reads git's progress until cancelled (it exited), and ends a clone that went silent. Silence alone isn't the end: git
    /// says nothing while it downloads one large LFS file, but the folder grows.
    private func watchProgress(of id: String, process: ManagedProcess, folder: ClonedFolder) async {
        var last = ""
        var quiet: Duration = .zero
        /// The folder's size half the limit ago, while it has been quiet since.
        var quietSize: Int64?
        while true {
            do { try await options.clock.sleep(for: options.poll) } catch { return }
            let text = process.stderrText
            guard text == last else {
                (last, quiet, quietSize) = (text, .zero, nil)
                if let progress = CloneOutput.progress(in: text), update(id, { ($0.phase, $0.percent) = (progress.phase, progress.percent) }) {
                    await publishNow()
                }
                continue
            }
            quiet += options.poll
            guard quiet >= options.stall / 2 else { continue }
            let size = try? await Deadline.run(seconds: 60, timeoutMessage: "The clone's folder took too long to read") { folder.size() }
            guard !Task.isCancelled else { return }
            quiet = .zero
            guard let size, size == quietSize else {
                quietSize = size
                continue
            }
            if let index = index(of: id) { entries[index].hasStalled = true }
            await process.terminate()
            return
        }
    }

    // MARK: State

    private func index(of id: String) -> Int? { entries.firstIndex { $0.clone.id == id } }

    /// Whether it changed.
    @discardableResult
    private func update(_ id: String, _ change: (inout ProjectClone) -> Void) -> Bool {
        guard let index = index(of: id) else { return false }
        let before = entries[index].clone
        change(&entries[index].clone)
        return entries[index].clone != before
    }

    private func end(_ id: String, _ change: (inout ProjectClone) -> Void) async {
        update(id, change)
        trimEnded()
        await publishNow()
    }

    private func trimEnded() {
        var extra = entries.count { !$0.clone.isRunning } - Self.maxEnded
        entries.removeAll { entry in
            guard extra > 0, !entry.clone.isRunning else { return false }
            extra -= 1
            return true
        }
    }

    /// One publish at a time, in order.
    private func publishNow() async {
        let (previous, clones, publish) = (lastPublish, clones, publish)
        let next = Task {
            await previous?.value
            await publish(clones)
        }
        lastPublish = next
        await next.value
    }

    // MARK: git

    /// Options given here aren't written to the clone's config. No submodules: their addresses come from the repository.
    static func arguments(url: String, path: String) -> [String] {
        ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false", "-c", "submodule.recurse=false", "-c", "core.askPass=",
         "-c", "credential.interactive=false", "clone", "--progress", "--no-recurse-submodules", "--", url, path]
    }

    /// The login shell's environment (its proxy, `SSH_AUTH_SOCK`), without what would point git at another repository, write
    /// traces or ask the person something.
    static func gitEnvironment(_ base: [String: String], options: Options) -> [String: String] {
        let dropped: Set = [
            "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES",
            "GIT_NAMESPACE", "GIT_CURL_VERBOSE", "GIT_PROTOCOL_FROM_USER", "SSH_ASKPASS",
        ]
        var environment = base.filter { !dropped.contains($0.key) && !$0.key.hasPrefix("GIT_TRACE") }
        environment.merge(Git.unattended) { _, added in added }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_ALLOW_PROTOCOL"] = options.protocols
        if let config = options.globalConfig {
            environment["GIT_CONFIG_GLOBAL"] = config.path
            environment["GIT_CONFIG_NOSYSTEM"] = "1"
        }
        environment["LC_ALL"] = "C"
        return environment
    }
}

/// The folder a clone goes in, and how to take back what was put there.
private struct ClonedFolder: Sendable {
    let claim: ProjectDestination.Claim
    private let device: dev_t
    private let inode: ino_t

    /// Nil when the folder is gone again.
    init?(_ claim: ProjectDestination.Claim) {
        var info = stat()
        guard lstat(claim.url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        self.claim = claim
        (device, inode) = (info.st_dev, info.st_ino)
    }

    func size() -> Int64 {
        let files = FileManager.default.enumerator(at: claim.url, includingPropertiesForKeys: [.fileSizeKey])
        var total: Int64 = 0
        while let file = files?.nextObject() as? URL { total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    /// Empties the claimed folder and removes the folders the claim made. Never touches a folder put in its place since.
    /// False when something stays behind.
    func remove() -> Bool {
        let path = claim.url.path
        var info = stat()
        guard lstat(path, &info) == 0 else {
            claim.release()
            return true
        }
        guard info.st_dev == device, info.st_ino == inode else { return true }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [] {
            try? FileManager.default.removeItem(atPath: path + "/" + name)
        }
        let isEmpty = (try? FileManager.default.contentsOfDirectory(atPath: path))?.isEmpty ?? false
        claim.release()
        return isEmpty
    }
}

/// UI tests clone without a network (#1726): `PERCOLATOR_CLONE_GIT_CONFIG` names the git config clones read instead of the
/// host's, whose `url.<file://…>.insteadOf` maps addresses to local repositories. Ignored outside DEBUG builds.
public enum CloneTestConfig {
    public static func url(
        environment: [String: String] = ProcessInfo.processInfo.environment, debug: Bool = PercolatorHome.isDebugBuild
    ) -> URL? {
        guard debug, let path = environment["PERCOLATOR_CLONE_GIT_CONFIG"], path.hasPrefix("/") else { return nil }
        return URL(fileURLWithPath: path)
    }
}
