import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// The repositories offered for a folder that isn't one (#1727).
@Suite(.timeLimit(.minutes(1))) struct HostRepositoryFinderTests {
    /// home/shop, filled by each test.
    private struct Tree {
        let temp: TempDir
        var home: URL { temp.url }
        var shop: URL { home.appending(path: "shop") }

        init(repos: [String] = []) throws {
            temp = try TempDir()
            try FileManager.default.createDirectory(at: shop, withIntermediateDirectories: true)
            for repo in repos { try repository("shop/\(repo)") }
        }

        func repository(_ path: String) throws {
            try FileManager.default.createDirectory(at: home.appending(path: "\(path)/.git"), withIntermediateDirectories: true)
        }

        func folder(_ path: String) throws {
            try FileManager.default.createDirectory(at: home.appending(path: path), withIntermediateDirectories: true)
        }

        func find(_ path: String = "~/shop", opened: String? = nil, projects: [String] = []) throws -> HostRepositories {
            try finder.find(in: path, opened: opened, projects: projects.map {
                Project(id: ProjectID(host: HostID(rawValue: "test"), local: $0), name: $0, path: $0, isGitRepository: true)
            })
        }

        var finder: HostRepositoryFinder { HostRepositoryFinder(home: home) }
    }

    @Test(arguments: [[], ["api"], ["api", "design-tokens", "web"]])
    func listsTheRepositoriesOneLevelDown(repos: [String]) throws {
        let tree = try Tree(repos: repos)
        defer { tree.temp.remove() }
        try tree.folder("shop/notes")
        try tree.repository("shop/group/deeper")
        try tree.repository("shop/.hidden")
        try "x".write(to: tree.shop.appending(path: "file.txt"), atomically: true, encoding: .utf8)
        #expect(try tree.find() == HostRepositories(path: tree.shop.canonicalized.path, names: repos))
    }

    @Test func aProjectIsLeftOut() throws {
        let tree = try Tree(repos: ["api", "web"])
        defer { tree.temp.remove() }
        #expect(try tree.find(projects: [tree.shop.canonicalized.path + "/api"]).names == ["web"])
    }

    /// Nothing in a repository is offered, its submodules and nested repositories included.
    @Test func aFolderInARepositoryHoldsNone() throws {
        let tree = try Tree(repos: ["api"])
        defer { tree.temp.remove() }
        try tree.repository("shop/api/vendored")
        try tree.repository("shop/api/libs/one")
        #expect(try tree.find("~/shop/api").names.isEmpty)
        #expect(try tree.find("~/shop/api/libs").names.isEmpty)
    }

    /// A linked worktree is a branch of a repository elsewhere; a submodule's checkout is one of its own.
    @Test func linkedWorktreesAreLeftOut() throws {
        let tree = try Tree(repos: ["api"])
        defer { tree.temp.remove() }
        for (name, directory) in [("api-fix", "/x/api/.git/worktrees/api-fix"), ("module", "/x/.git/modules/module")] {
            try tree.folder("shop/\(name)")
            try "gitdir: \(directory)\n".write(to: tree.shop.appending(path: "\(name)/.git"), atomically: true, encoding: .utf8)
        }
        #expect(try tree.find().names == ["api", "module"])
    }

    @Test func linksInTheFolderAreNotFollowed() throws {
        let tree = try Tree(repos: ["api"])
        defer { tree.temp.remove() }
        try tree.repository("elsewhere")
        try FileManager.default.createSymbolicLink(at: tree.shop.appending(path: "linked"), withDestinationURL: tree.home.appending(path: "elsewhere"))
        #expect(try tree.find().names == ["api"])
        // The folder picked may be a link itself, as adding it resolves it.
        try FileManager.default.createSymbolicLink(at: tree.home.appending(path: "alias"), withDestinationURL: tree.shop)
        #expect(try tree.find("~/alias") == HostRepositories(path: tree.shop.canonicalized.path, names: ["api"]))
    }

    @Test func bothCapsSayThereIsMore() throws {
        let tree = try Tree(repos: ["a", "b", "c"])
        defer { tree.temp.remove() }
        func find(folders: Int, repositories: Int) throws -> HostRepositories {
            try HostRepositoryFinder(home: tree.home, maxFolders: folders, maxRepositories: repositories).find(in: tree.shop.path, opened: nil, projects: [])
        }
        let whole = try find(folders: 3, repositories: 3), few = try find(folders: 3, repositories: 2), short = try find(folders: 2, repositories: 3)
        #expect(whole.names == ["a", "b", "c"] && !whole.isPartial)
        #expect(few.names == ["a", "b"] && few.isPartial)
        #expect(short.names == ["a", "b"] && short.isPartial)
    }

    @Test func unreadableFolders() throws {
        let tree = try Tree(repos: ["api", "locked"])
        let locked = tree.shop.appending(path: "locked").path, shop = tree.shop.path
        defer {
            for path in [shop, locked] { chmod(path, 0o755) }
            tree.temp.remove()
        }
        chmod(locked, 0)
        #expect(try tree.find().names == ["api"])
        chmod(shop, 0)
        #expect { try tree.find() } throws: { ($0 as? ProtocolError)?.code == .permissionDenied }
        #expect { try tree.find("~/gone") } throws: { ($0 as? ProtocolError)?.code == .notFound }
    }

    /// Highlighting a folder macOS guards, or the home it is in, must not prompt on the host's screen.
    @Test func aGuardedFolderIsLookedIntoOnlyOnceOpenedOrConfirmed() throws {
        let tree = try Tree()
        defer { tree.temp.remove() }
        try tree.repository("Documents/api")
        try tree.repository("Documents/shop/web")
        try tree.repository("Downloads")
        try tree.repository("dotfiles")
        try FileManager.default.createSymbolicLink(at: tree.home.appending(path: "papers"), withDestinationURL: tree.home.appending(path: "Documents"))
        for path in ["~/Documents", "~/papers"] {
            for opened in [nil, "~"] {
                let found = try tree.find(path, opened: opened)
                #expect(found.unchecked && found.names.isEmpty, "\(path) \(opened ?? "nil")")
            }
            #expect(try tree.find(path, opened: path).names == ["api"])
        }
        #expect(try tree.find("~/Documents/shop", opened: "~/Documents").names == ["web"])
        #expect(try tree.find("~", opened: "~").names == ["dotfiles"])
    }

    /// Other apps' data and a photo library, which macOS guards too.
    @Test func homesLibraryWaitsForReturnAndPhotosIsNeverLookedInto() throws {
        let tree = try Tree()
        defer { tree.temp.remove() }
        try tree.repository("Library/Containers/app")
        try tree.repository("Pictures/Photos Library.photoslibrary")
        try tree.repository("Pictures/site")
        for path in ["~/Library", "~/Library/Containers"] {
            #expect(try tree.find(path, opened: "~/Library").unchecked == (path != "~/Library"), "\(path)")
            #expect(try tree.find(path, opened: "~").unchecked, "\(path)")
        }
        #expect(try tree.find("~/Library/Containers", opened: "~/Library/Containers").names == ["app"])
        #expect(try tree.find("~/Pictures", opened: "~/Pictures").names == ["site"])
    }
}
