import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The repositories suggested from the conversations the agents keep (#1728).
@Suite(.timeLimit(.minutes(1))) struct UsedRepositoryFinderTests {
    private struct Tree {
        let temp: TempDir
        var home: URL { temp.url.appending(path: "home") }

        init(repos: [String] = []) throws {
            temp = try TempDir()
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            for repo in repos { try folder("\(repo)/.git") }
        }

        func folder(_ path: String) throws {
            try FileManager.default.createDirectory(at: home.appending(path: path), withIntermediateDirectories: true)
        }

        /// A linked worktree at `path` whose `.git` file holds `gitdir`.
        func worktree(_ path: String, gitdir: String) throws {
            try folder(path)
            try "gitdir: \(gitdir)\n".write(to: home.appending(path: "\(path)/.git"), atomically: true, encoding: .utf8)
        }

        func path(_ relative: String) -> String { home.canonicalized.path + "/" + relative }

        /// One conversation per folder, used a day later each.
        func find(_ folders: [String], provider: ProviderID = .claude, projects: [String] = [], includesGuarded: Bool = false) -> HostUsedRepositories {
            let stored = folders.enumerated().map {
                StoredConversation(id: "\($0)", folder: $1.hasPrefix("/") ? $1 : home.path + "/" + $1, lastUsed: ConversationStores.date(Double($0 + 1)))
            }
            return find([provider: stored], projects: projects, includesGuarded: includesGuarded)
        }

        func find(_ stored: [ProviderID: [StoredConversation]], projects: [String] = [], includesGuarded: Bool = false) -> HostUsedRepositories {
            UsedRepositoryFinder(home: home, syncedHomeFolders: ["Documents"], includesGuarded: includesGuarded).find(stored, projects: projects.map {
                Project(id: ProjectID(host: HostID(rawValue: "test"), local: $0), name: $0, path: $0, isGitRepository: true)
            })
        }
    }

    private func use(_ provider: ProviderID, _ count: Int, days: Double) -> UsedRepository.Use {
        UsedRepository.Use(provider: provider, conversations: count, lastUsed: ConversationStores.date(days))
    }

    @Test func countsEachRepositoryOnceMostRecentFirst() throws {
        let tree = try Tree(repos: ["app", "web"])
        defer { tree.temp.remove() }
        try tree.folder("app/Sources/Deep")
        func stored(_ id: String, _ folder: String, _ days: Double) -> StoredConversation {
            StoredConversation(id: id, folder: tree.home.path + "/" + folder, lastUsed: ConversationStores.date(days))
        }
        let found = tree.find([
            .claude: [
                stored("a", "app", 1), stored("b", "app/Sources/Deep", 5), stored("c", "web", 9),
                // The same conversation in another home.
                stored("a", "app", 2),
            ],
            .codex: [stored("a", "app", 7)],
        ])
        #expect(found == HostUsedRepositories(home: tree.home.canonicalized.path, repositories: [
            UsedRepository(path: tree.path("web"), uses: [use(.claude, 1, days: 9)]),
            UsedRepository(path: tree.path("app"), uses: [use(.codex, 1, days: 7), use(.claude, 2, days: 5)]),
        ]))
    }

    @Test func worktreesAreTheirMainRepository() throws {
        let tree = try Tree(repos: ["app", "trees/app"])
        defer { tree.temp.remove() }
        try tree.worktree("trees/fix", gitdir: tree.path("app/.git/worktrees/fix"))
        try tree.worktree("trees/relative", gitdir: "../../app/.git/worktrees/relative")
        try tree.folder("trees/fix/Sources")
        // A submodule's checkout is a repository of its own.
        try tree.worktree("app/module", gitdir: "../.git/modules/module")
        let found = tree.find(["app/module", "trees/fix/Sources", "trees/relative", "app"])
        #expect(found.repositories == [
            UsedRepository(path: tree.path("app"), uses: [use(.claude, 3, days: 4)]),
            UsedRepository(path: tree.path("app/module"), uses: [use(.claude, 1, days: 1)]),
        ])
    }

    /// A worktree of a bare repository, and one whose repository is gone, have no main checkout to add.
    @Test func whatIsGoneOrNoRepositoryIsLeftOut() throws {
        let tree = try Tree(repos: ["app"])
        defer { tree.temp.remove() }
        try tree.folder("plain")
        try tree.folder("store.git/worktrees/one")
        try tree.worktree("one", gitdir: tree.path("store.git/worktrees/one"))
        try tree.worktree("orphan", gitdir: tree.path("removed/.git/worktrees/orphan"))
        try Data().write(to: tree.home.appending(path: "app/file"))
        let found = tree.find(["plain", "one", "orphan", "missing", "app/removed", "app/file", "/", "/\0"])
        #expect(found == HostUsedRepositories(home: tree.home.canonicalized.path))
        #expect(tree.find([StoredConversation(id: "a", folder: "app", lastUsed: .now)].map(\.folder)).repositories.count == 1)
        #expect(tree.find([.claude: [StoredConversation(id: "a", folder: "relative/app", lastUsed: .now)]]).repositories.isEmpty)
    }

    @Test func projectsAreLeftOutTheirWorktreesIncluded() throws {
        let tree = try Tree(repos: ["app", "web"])
        defer { tree.temp.remove() }
        try tree.worktree("fix", gitdir: tree.path("app/.git/worktrees/fix"))
        #expect(tree.find(["app", "fix", "web"], projects: [tree.path("app")]).repositories.map(\.path) == [tree.path("web")])
    }

    /// Documents waits for the person; what leads there from elsewhere too.
    @Test func guardedFoldersWaitForThePerson() throws {
        let tree = try Tree(repos: ["Documents/notes", "app"])
        defer { tree.temp.remove() }
        try tree.worktree("tree", gitdir: tree.path("Documents/notes/.git/worktrees/tree"))
        try FileManager.default.createSymbolicLink(at: tree.home.appending(path: "link"), withDestinationURL: tree.home.appending(path: "Documents/notes"))
        for folder in ["Documents/notes", "Documents/gone", "tree", "link", "Library/Containers/x"] {
            let found = tree.find([folder, "app"])
            #expect(found.unchecked && found.repositories.map(\.path) == [tree.path("app")], "\(folder)")
        }
        let confirmed = tree.find(["Documents/notes", "Documents/gone", "tree", "link"], includesGuarded: true)
        #expect(!confirmed.unchecked)
        #expect(confirmed.repositories == [UsedRepository(path: tree.path("Documents/notes"), uses: [use(.claude, 3, days: 4)], risk: .iCloud)])
        // A project there leaves nothing to ask about.
        #expect(!tree.find(["Documents/notes/Sources"], projects: [tree.path("Documents/notes")]).unchecked)
    }

    /// macOS said no after the person asked: it isn't taken for a folder that is gone.
    @Test func aGuardedFolderThatIsRefusedStaysUnchecked() throws {
        let tree = try Tree(repos: ["Documents/notes", "app"])
        let notes = tree.home.appending(path: "Documents")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: notes.path)
            tree.temp.remove()
        }
        try tree.worktree("tree", gitdir: tree.path("Documents/notes/.git/worktrees/tree"))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: notes.path)
        for folder in ["Documents/notes", "tree"] {
            let found = tree.find([folder, "app"], includesGuarded: true)
            #expect(found.unchecked && found.repositories.map(\.path) == [tree.path("app")], "\(folder)")
        }
        let timeout = ProtocolError(code: .internalError, message: UsedRepositoryFinder.timeoutMessage)
        #expect((UsedRepositoryFinder.explaining(timeout, includesGuarded: true) as? ProtocolError)?.code == .permissionDenied)
        #expect((UsedRepositoryFinder.explaining(timeout, includesGuarded: false) as? ProtocolError) == timeout)
    }

    /// A store linked into Documents isn't opened until the person asks.
    @Test func aStoreInAGuardedFolderWaitsForThePerson() throws {
        let tree = try Tree(repos: ["app"])
        defer { tree.temp.remove() }
        try ConversationStores.claude(tree.home.appending(path: "Documents/claude"), id: "a", folder: tree.path("app"))
        let linked = tree.home.appending(path: ".claude")
        try FileManager.default.createSymbolicLink(atPath: linked.path, withDestinationPath: "./x/../Documents/claude")
        func find(_ includesGuarded: Bool) -> HostUsedRepositories {
            UsedRepositoryFinder(home: tree.home, includesGuarded: includesGuarded).find(
                reading: { [.claude: ClaudeProvider().storedConversations(in: linked, mayRead: $0)] }, projects: [])
        }
        try tree.folder("x")
        #expect(find(false).unchecked && find(false).repositories.isEmpty)
        #expect(!find(true).unchecked && find(true).repositories.map(\.name) == ["app"])
    }

    @Test func linksAreFollowedOnlyUpToAGuardedFolder() throws {
        let tree = try Tree(repos: ["app"])
        defer { tree.temp.remove() }
        func link(_ name: String, _ target: String) throws {
            try FileManager.default.createSymbolicLink(atPath: tree.home.path + "/" + name, withDestinationPath: target)
        }
        try link("one", "two/notes")
        try link("two", tree.home.path + "/Documents")
        try link("loop", "loop")
        try link("fine", "app")
        func place(_ name: String) -> String? { HostRepositoryFinder.guardedPlace(of: tree.home.appending(path: name), home: tree.home)?.path }
        #expect(place("one/deep")?.hasSuffix("/home/Documents/notes/deep") == true)
        #expect(place("loop") == nil && place("fine/Sources") == nil && place("missing/x") == nil)
    }

    /// `git clone --bare <url> app/.git` with the worktrees in `app`: nothing is checked out in `app` itself.
    @Test(arguments: [("config", "[core]\n\tbare = true\n", true), ("config", "[core]\n\tBare\n", true), ("config.worktree", "[core]\n\tbare = true\n", true),
                      ("config", "[core]\n\tbare = true\n\tbare = false\n", false), ("config", "[other]\n\tbare = true\n", false)])
    func aBareRepositoryIsNoProject(file: String, text: String, isBare: Bool) throws {
        let tree = try Tree(repos: ["app"])
        defer { tree.temp.remove() }
        try text.write(to: tree.home.appending(path: "app/.git/\(file)"), atomically: true, encoding: .utf8)
        try tree.worktree("app/main", gitdir: tree.path("app/.git/worktrees/main"))
        #expect(tree.find(["app/main", "app"]).repositories.isEmpty == isBare)
    }

    @Test func theOnesUsedLastAreKept() throws {
        let tree = try Tree(repos: ["a", "b", "c"])
        defer { tree.temp.remove() }
        let stored = ["a", "b", "c"].enumerated().map {
            StoredConversation(id: $1, folder: tree.path($1), lastUsed: ConversationStores.date($0 == 0 ? 90_000 : Double($0)))
        }
        let now = ConversationStores.date(10)
        let found = UsedRepositoryFinder(home: tree.home, maxRepositories: 2, now: now).find([.codex: stored], projects: [])
        #expect(found.repositories.map(\.name) == ["a", "c"])
        #expect(found.repositories.first?.lastUsed == now, "a clock that was ahead")
    }
}
