import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// #1726: cloning into a project. Real git reads `git.test` addresses from local repositories (`insteadOf`), never the network;
/// a scripted one stands in where a clone has to be caught half-way.
@Suite(.timeLimit(.minutes(1))) struct ProjectClonerTests {
    private struct Rig {
        let temp: TempDir
        let cloner: ProjectCloner
        let clock: ManualClock
        let published: Locked<[[ProjectClone]]>
        let added: Locked<[(path: String, space: SpaceID?, hadFiles: Bool)]>
        var code: URL { temp.url.appending(path: "Code") }
        var config: URL { temp.url.appending(path: "gitconfig") }
        /// What the scripted git runs, with its arguments.
        var script: URL { temp.url.appending(path: "bin/behaviour") }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: temp.url.appending(path: path).path) }
        func read(_ path: String) -> String? { try? String(contentsOf: temp.url.appending(path: path), encoding: .utf8) }
        func start(_ url: String = "https://git.test/acme/other.git", name: String? = nil, space: SpaceID? = nil) async throws -> ProjectClone {
            try await cloner.start(url: url, parent: code.path, name: name, space: space)
        }
    }

    private struct Refused: Error, LocalizedError { var errorDescription: String? { "no room" } }

    /// `fake`: the scripted git's body; `$dest` is the destination. Nil: the real one.
    private func rig(fake: String? = nil, manual: Bool = false, addFails: Bool = false, environment: [String: String] = [:]) async throws -> Rig {
        let temp = try TempDir()
        let clock = ManualClock()
        var options = ProjectCloner.Options()
        options.home = temp.url
        options.protocols += ":file"
        options.globalConfig = temp.url.appending(path: "gitconfig")
        options.poll = .milliseconds(5)
        options.registry = ProcessGroupRegistry()
        if manual { (options.clock, options.poll) = (clock, .seconds(1)) }
        if let fake {
            options.git = temp.url.appending(path: "bin/git")
            try FakeExecutable.install("#!/bin/sh\nhere=$(dirname \"$0\")/..\nfor dest; do :; done\n. \"$here/bin/behaviour\"\n", at: options.git)
            try fake.write(to: temp.url.appending(path: "bin/behaviour"), atomically: true, encoding: .utf8)
        }
        let published = Locked<[[ProjectClone]]>([]), added = Locked<[(path: String, space: SpaceID?, hadFiles: Bool)]>([])
        let base = ["PATH": "/usr/bin:/bin", "HOME": temp.url.path].merging(environment) { $1 }
        let cloner = ProjectCloner(
            options: options, environment: { base },
            addProject: { path, space, _ in
                added.withLock { $0.append((path, space, FileManager.default.fileExists(atPath: path + "/README.md"))) }
                if addFails { throw Refused() }
                return Project(id: ProjectID(host: ManagerFixture.host, local: "p"), name: "Other", path: path, isGitRepository: true)
            },
            publish: { clones in published.withLock { $0.append(clones) } })
        return Rig(temp: temp, cloner: cloner, clock: clock, published: published, added: added)
    }

    /// A local repository that `https://git.test/acme/other.git` reads from.
    private func serve(_ r: Rig, extraConfig: String = "") async throws {
        let repo = try await GitFixture.makeRepository(in: r.temp.url, name: "other.git")
        try "[url \"file://\(repo.deletingLastPathComponent().path)/\"]\n\tinsteadOf = https://git.test/acme/\n\(extraConfig)"
            .write(to: r.config, atomically: true, encoding: .utf8)
    }

    private static let space = SpaceID(host: ManagerFixture.host, local: "s")

    // MARK: Success

    @Test func clonesThenAddsTheProject() async throws {
        let r = try await rig()
        defer { r.temp.remove() }
        try await serve(r)
        let clone = try await r.start(space: Self.space)
        #expect(clone.isRunning && clone.path == r.code.appending(path: "other").path)
        let ended = try #require(await r.cloner.finished(clone.id))
        #expect(ended.phase == .finished && ended.projectID?.local == "p" && ended.failure == nil)
        let added = r.added.withLock { $0 }
        #expect(added.count == 1 && added.first?.path == clone.path && added.first?.space == Self.space)
        #expect(added.first?.hadFiles == true, "the project came before its files")
        let phases = r.published.withLock { $0.compactMap(\.first?.phase) }
        #expect(phases.first == .connecting && phases.suffix(2) == [.adding, .finished])
        #expect(try await Git().run(["remote", "get-url", "origin"], in: URL(filePath: clone.path)).contains("other.git"))
        #expect(await r.cloner.runningCount == 0)
    }

    @Test func clonesIntoAnEmptyFolderUnderAnotherName() async throws {
        let r = try await rig()
        defer { r.temp.remove() }
        try await serve(r)
        try FileManager.default.createDirectory(at: r.code.appending(path: "mine"), withIntermediateDirectories: true)
        let clone = try await r.start(name: "mine")
        #expect(await r.cloner.finished(clone.id)?.phase == .finished)
        #expect(r.exists("Code/mine/README.md"))
    }

    @Test func saysHowFarItIs() async throws {
        let r = try await rig(fake: """
            printf 'Receiving objects:  42%% (42/100)\\r' >&2
            until [ -e "$here/next" ]; do sleep 0.01; done
            printf 'Resolving deltas:  10%% (1/10)\\r' >&2
            until [ -e "$here/go" ]; do sleep 0.01; done
            touch "$dest/README.md"
            """)
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await waitFor { await r.cloner.clones.first?.percent == 42 })
        #expect(await r.cloner.clones.first?.phase == .receiving)
        try Data().write(to: r.temp.url.appending(path: "next"))
        #expect(await waitFor { await r.cloner.clones.first?.phase == .resolving })
        try Data().write(to: r.temp.url.appending(path: "go"))
        let ended = await r.cloner.finished(clone.id)
        #expect(ended?.phase == .finished && ended?.percent == nil)
    }

    // MARK: Cancel and failure

    private static let hangs = "mkdir -p \"$dest/.git/objects\"; touch \"$dest/half\" \"$here/started\"; ln -s \"$here/keep\" \"$dest/link\"; sleep 600 & wait"

    @Test func cancellingLeavesNothing() async throws {
        let r = try await rig(fake: Self.hangs)
        defer { r.temp.remove() }
        // A link in the half-made clone is removed, never followed.
        try FileManager.default.createDirectory(at: r.temp.url.appending(path: "keep/inside"), withIntermediateDirectories: true)
        let clone = try await r.start()
        #expect(await waitFor { r.exists("started") })
        await r.cloner.cancel(clone.id)
        #expect(!r.exists("Code"), "the parent it made stays behind")
        #expect(r.exists("keep/inside"))
        #expect(await r.cloner.clones.isEmpty)
        #expect(r.published.withLock { $0.last } == [])
        #expect(r.added.withLock { $0.isEmpty })
        await r.cloner.cancel("unknown")
    }

    @Test func aMissingRepositoryFailsAndCleansUp() async throws {
        let r = try await rig()
        defer { r.temp.remove() }
        try await serve(r)
        try FileManager.default.createDirectory(at: r.code.appending(path: "gone"), withIntermediateDirectories: true)
        let clone = try await r.start("https://git.test/acme/gone")
        let ended = try #require(await r.cloner.finished(clone.id))
        #expect(ended.phase == .failed && ended.failure?.kind == .notFound && ended.failure?.leftFiles == nil)
        // The folder was the person's.
        #expect(try FileManager.default.contentsOfDirectory(atPath: clone.path) == [])
        // Kept until dismissed.
        #expect(await r.cloner.clones == [ended])
        await r.cloner.cancel(clone.id)
        #expect(await r.cloner.clones.isEmpty)
        #expect(await r.cloner.finished(clone.id) == nil)
    }

    @Test func aProjectThatCannotBeAddedCleansUp() async throws {
        let r = try await rig(addFails: true)
        defer { r.temp.remove() }
        try await serve(r)
        let clone = try await r.start()
        let failure = await r.cloner.finished(clone.id)?.failure
        #expect(failure == ProjectCloneFailure(kind: .other, message: "no room"))
        #expect(!r.exists("Code"))
    }

    /// Something else took the folder's place: it isn't the clone's to remove.
    @Test func aFolderPutInItsPlaceIsKept() async throws {
        let r = try await rig(fake: "mv \"$dest\" \"$dest.old\"; mkdir \"$dest\"; touch \"$dest/theirs\"; exit 1")
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await r.cloner.finished(clone.id)?.phase == .failed)
        #expect(r.exists("Code/other/theirs"))
    }

    /// The folder is gone by the time the clone fails: nothing is left, and the parents it made go too.
    @Test func aFolderThatIsGoneLeavesNothing() async throws {
        let r = try await rig(fake: "rm -rf \"$dest\"; exit 1")
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await r.cloner.finished(clone.id)?.failure.map { $0.leftFiles != true } == true)
        #expect(!r.exists("Code"))
    }

    @Test func whatCannotBeRemovedIsSaid() async throws {
        let r = try await rig(fake: "mkdir \"$dest/locked\"; touch \"$dest/locked/file\"; chmod 500 \"$dest/locked\"; exit 1")
        defer {
            chmod(r.code.appending(path: "other/locked").path, 0o700)
            r.temp.remove()
        }
        let clone = try await r.start()
        #expect(await r.cloner.finished(clone.id)?.failure?.leftFiles == true)
    }

    @Test func aSilentCloneFails() async throws {
        let r = try await rig(fake: Self.hangs, manual: true)
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await waitFor { r.exists("started") })
        while await r.cloner.clones.first?.isRunning == true, !Task.isCancelled {
            if r.clock.sleeperCount > 0 { r.clock.advance(by: .seconds(1)) }
            await Task.yield()
        }
        #expect(await r.cloner.finished(clone.id)?.failure?.kind == .stalled)
        #expect(r.clock.now.offset >= .seconds(600))
        #expect(!r.exists("Code"))
    }

    /// git is silent while one large LFS file comes in: what is downloaded counts as life.
    @Test func aSilentCloneWhoseFolderGrowsGoesOn() async throws {
        let r = try await rig(fake: Self.hangs, manual: true)
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await waitFor { r.exists("started") })
        let part = URL(fileURLWithPath: clone.path).appending(path: "part")
        var bytes = 0
        while r.clock.now.offset < .seconds(2000), !Task.isCancelled {
            if r.clock.sleeperCount > 0 {
                bytes += 1
                try Data(repeating: 0, count: bytes).write(to: part)
                r.clock.advance(by: .seconds(1))
            }
            await Task.yield()
        }
        #expect(await r.cloner.clones.first?.isRunning == true)
        await r.cloner.cancel(clone.id)
        #expect(!r.exists("Code"))
    }

    @Test func stoppingEndsEveryCloneAndStartsNone() async throws {
        let r = try await rig(fake: Self.hangs)
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await waitFor { r.exists("started") })
        await r.cloner.stop()
        await r.cloner.cleanedUp()
        #expect(!r.exists("Code"))
        #expect(r.published.withLock { $0.last?.first }?.failure?.kind == .interrupted)
        #expect(await r.cloner.finished(clone.id)?.phase == .failed)
        await #expect(throws: ProtocolError.self) { try await r.start() }
        #expect(!r.exists("Code"))
    }

    // MARK: Destinations

    @Test func aTakenDestinationIsRefused() async throws {
        let r = try await rig(fake: "touch \"$here/ran\"")
        defer { r.temp.remove() }
        try FileManager.default.createDirectory(at: r.code.appending(path: "other/mine"), withIntermediateDirectories: true)
        let error = await #expect(throws: ProtocolError.self) { try await r.start() }
        #expect(error?.code == .invalidRequest && error?.message.contains("isn't empty") == true)
        await #expect(throws: ProtocolError.self) { try await r.start(name: "../out") }
        #expect(!r.exists("ran") && r.exists("Code/other/mine"))
        #expect(await r.cloner.clones.isEmpty)
    }

    /// The first clone's folder is still empty: only the cloner knows it is taken.
    @Test func twoClonesNeverShareAFolder() async throws {
        let r = try await rig(fake: "touch \"$here/started\"; sleep 600 & wait")
        defer { r.temp.remove() }
        async let one = Result { try await r.start() }
        async let two = Result { try await r.start(name: "OTHER") }
        let results = await [one, two]
        let started = results.compactMap { try? $0.get() }
        try #require(started.count == 1)
        #expect(r.exists("Code/other"), "the refused one removed the other's folder")
        await #expect(throws: ProtocolError.self) {
            try await r.cloner.start(url: "a/inner", parent: started[0].path)
        }
        await r.cloner.stop()
    }

    @Test func onlySoManyRunAndFewEndedAreKept() async throws {
        let r = try await rig(fake: "[ -e \"$here/fail\" ] && exit 1; sleep 600 & wait")
        defer { r.temp.remove() }
        var ids: [String] = []
        for index in 0 ..< ProjectCloner.maxRunning { ids.append(try await r.start(name: "r\(index)").id) }
        let error = await #expect(throws: ProtocolError.self) { try await r.start(name: "more") }
        #expect(error?.message.contains("already") == true)
        #expect(!r.exists("Code/more"))
        for id in ids { await r.cloner.cancel(id) }
        try Data().write(to: r.temp.url.appending(path: "fail"))
        for index in 0 ... ProjectCloner.maxEnded { _ = await r.cloner.finished(try await r.start(name: "f\(index)").id) }
        let kept = await r.cloner.clones.map { URL(filePath: $0.path).lastPathComponent }
        #expect(kept == (1 ... ProjectCloner.maxEnded).map { "f\($0)" })
    }

    /// The oldest entry, ending last, is pushed out by the ones that ended since; who waits for it still hears how it ended.
    @Test func aCloneThatOutlivesManyStillSaysHowItEnded() async throws {
        let r = try await rig(fake: """
            case "$dest" in */slow) until [ -e "$here/go" ]; do sleep 0.01; done; touch "$dest/README.md";; *) exit 1;; esac
            """)
        defer { r.temp.remove() }
        let slow = try await r.start(name: "slow")
        let waiting = Task { await r.cloner.finished(slow.id) }
        for index in 0 ..< ProjectCloner.maxEnded { _ = await r.cloner.finished(try await r.start(name: "f\(index)").id) }
        try Data().write(to: r.temp.url.appending(path: "go"))
        #expect(await waiting.value?.projectID?.local == "p")
        #expect(await !r.cloner.clones.contains { $0.id == slow.id })
    }

    // MARK: Untrusted

    @Test(arguments: [
        "--upload-pack=touch ran", "ext::sh -c touch% ran", "file:///etc", "/etc/repo", "-u/x", "ssh://-oProxyCommand=touch/a/b",
        "-oProxyCommand=x:a/b", "https://me:secret@git.test/a/b", "",
    ])
    func aHostileAddressNeverReachesGit(url: String) async throws {
        let r = try await rig(fake: "touch \"$here/ran\"")
        defer { r.temp.remove() }
        let error = await #expect(throws: ProtocolError.self) { try await r.start(url) }
        #expect(error?.code == .invalidRequest && error?.message.contains("secret") == false)
        #expect(!r.exists("Code") && !r.exists("ran"))
    }

    /// Whatever the host's config makes of an address, no helper outside the list runs.
    @Test func aRewrittenAddressCannotLeaveTheTransports() async throws {
        let r = try await rig()
        defer { r.temp.remove() }
        let ran = r.temp.url.appending(path: "ran").path
        try "[url \"ext::sh -c touch% \(ran)% \"]\n\tinsteadOf = https://git.test/\n[protocol]\n\tallow = always\n"
            .write(to: r.config, atomically: true, encoding: .utf8)
        let clone = try await r.start("https://git.test/a/b")
        #expect(await r.cloner.finished(clone.id)?.phase == .failed)
        #expect(!r.exists("ran"))
    }

    /// Neither hooks nor a repository's submodules run with a clone.
    @Test func nothingRunsWithTheCheckout() async throws {
        let r = try await rig()
        defer { r.temp.remove() }
        let template = r.temp.url.appending(path: "template/hooks/post-checkout")
        try FakeExecutable.install("#!/bin/sh\ntouch \"$(git rev-parse --show-toplevel)/hooked\"\n", at: template)
        try await serve(r, extraConfig: "[init]\n\ttemplateDir = \(r.temp.url.path)/template\n[submodule]\n\trecurse = true\n")
        let repo = r.temp.url.appending(path: "other.git")
        try GitFixture.write("[submodule \"s\"]\n\tpath = s\n\turl = https://git.test/acme/other.git\n", to: ".gitmodules", in: repo)
        let head = try await GitFixture.git(["rev-parse", "HEAD"], in: repo).trimmingCharacters(in: .whitespacesAndNewlines)
        try await GitFixture.git(["update-index", "--add", "--cacheinfo", "160000,\(head),s"], in: repo)
        try await GitFixture.git(["add", ".gitmodules"], in: repo)
        try await GitFixture.git(["commit", "-m", "submodule"], in: repo)
        let clone = try await r.start()
        #expect(await r.cloner.finished(clone.id)?.phase == .finished)
        #expect(r.exists("Code/other/.gitmodules") && !r.exists("Code/other/s/README.md") && !r.exists("Code/other/hooked"))
    }

    // MARK: No questions

    /// A real git asked to sign in fails at once: it has no terminal, no askpass and no one to ask.
    @Test func aHostThatAsksToSignInFailsWithoutAPrompt() async throws {
        let server = try await LoopbackHTTPServer.start { _ in
            .body(Data(), status: 401, headers: ["WWW-Authenticate": "Basic realm=\"git\""])
        }
        defer { server.stop() }
        let asked = "#!/bin/sh\ntouch \"$(dirname \"$0\")/asked\"\necho secret\n"
        let askpass = try TempDir()
        defer { askpass.remove() }
        let program = askpass.url.appending(path: "askpass")
        try FakeExecutable.install(asked, at: program)
        let r = try await rig(environment: ["GIT_ASKPASS": program.path, "SSH_ASKPASS": program.path, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0"])
        defer { r.temp.remove() }
        try "[core]\n\taskPass = \(program.path)\n".write(to: r.config, atomically: true, encoding: .utf8)
        let clone = try await r.start("http://127.0.0.1:\(server.port)/acme/private")
        let ended = await r.cloner.finished(clone.id)
        #expect(ended?.failure?.kind == .signIn, "\(ended?.failure?.message ?? "")")
        #expect(!FileManager.default.fileExists(atPath: askpass.url.appending(path: "asked").path))
        #expect(!r.exists("Code"))
    }

    @Test func gitHasNoTerminalAndNothingToReadFrom() async throws {
        let r = try await rig(fake: """
            if (: < /dev/tty) 2>/dev/null; then echo tty; else echo none; fi > "$here/tty"
            cat > "$here/stdin"
            pwd > "$here/cwd"
            env > "$here/env"
            printf '%s\\n' "$@" > "$here/args"
            """, environment: ["GIT_DIR": "/elsewhere", "GIT_TRACE": "/tmp/trace", "GIT_SSH_COMMAND": "ssh -i key", "SSH_ASKPASS": "/bin/x"])
        defer { r.temp.remove() }
        let clone = try await r.start()
        #expect(await r.cloner.finished(clone.id)?.phase == .finished)
        #expect(r.read("tty") == "none\n" && r.read("stdin")?.isEmpty == true && r.read("cwd") == "/\n")
        let env = Set((r.read("env") ?? "").split(separator: "\n").map(String.init))
        #expect(env.isSuperset(of: [
            "GIT_TERMINAL_PROMPT=0", "GIT_ASKPASS=", "SSH_ASKPASS_REQUIRE=never", "GCM_INTERACTIVE=never", "LC_ALL=C", "GIT_SSH_COMMAND=ssh -i key",
            "GIT_ALLOW_PROTOCOL=https:http:ssh:git:file",
        ]))
        #expect(!env.contains { $0.hasPrefix("GIT_DIR=") || $0.hasPrefix("GIT_TRACE") || $0.hasPrefix("SSH_ASKPASS=") })
        let args = (r.read("args") ?? "").split(separator: "\n").map(String.init)
        #expect(args.suffix(3) == ["--", "https://git.test/acme/other.git", clone.path])
    }

    @Test func aGitThatCannotStartLeavesNothing() async throws {
        let r = try await rig(fake: "")
        defer { r.temp.remove() }
        try FileManager.default.removeItem(at: r.temp.url.appending(path: "bin/git"))
        let error = await #expect(throws: ProtocolError.self) { try await r.start() }
        #expect(error?.code == .internalError)
        #expect(!r.exists("Code"))
    }

    @Test func theTestConfigIsForDebugBuildsOnly() {
        let environment = ["PERCOLATOR_CLONE_GIT_CONFIG": "/x/config"]
        #expect(CloneTestConfig.url(environment: environment, debug: true)?.path == "/x/config")
        #expect(CloneTestConfig.url(environment: environment, debug: false) == nil)
        #expect(CloneTestConfig.url(environment: ["PERCOLATOR_CLONE_GIT_CONFIG": "x"], debug: true) == nil)
        #expect(ProjectCloner.Options.daemon(registry: .shared, testConfig: nil).protocols == "https:http:ssh:git")
        #expect(ProjectCloner.Options.daemon(registry: .shared, testConfig: URL(filePath: "/x")).protocols.hasSuffix(":file"))
    }
}

private extension Result where Failure == any Error {
    init(_ body: () async throws -> Success) async {
        do { self = .success(try await body()) } catch { self = .failure(error) }
    }
}
