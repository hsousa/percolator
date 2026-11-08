import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct HostBrowserTests {
    static let host = HostID(rawValue: "test")

    /// home/{Desktop, Code/personal/{arbor (.git, project), homelab (.git + .percolator.json), plain, .dot, notes.txt, alias -> arbor}}
    private struct Tree {
        let temp: TempDir
        var home: URL { temp.url }
        var personal: URL { home.appending(path: "Code/personal") }
        var arbor: URL { personal.appending(path: "arbor") }
        let project: Project
    }

    private func makeTree() throws -> Tree {
        let temp = try TempDir()
        let fm = FileManager.default
        let personal = temp.url.appending(path: "Code/personal")
        for folder in ["arbor/.git", "homelab/.git", "plain", ".dot"] {
            try fm.createDirectory(at: personal.appending(path: folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: temp.url.appending(path: "Desktop"), withIntermediateDirectories: true)
        try "{}".write(to: personal.appending(path: "homelab/.percolator.json"), atomically: true, encoding: .utf8)
        try "x".write(to: personal.appending(path: "notes.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: personal.appending(path: "alias").path, withDestinationPath: personal.appending(path: "arbor").path)
        let project = Project(id: ProjectID(host: Self.host, local: "arbor"), name: "arbor", path: personal.appending(path: "arbor").path, isGitRepository: true)
        return Tree(temp: temp, project: project)
    }

    @Test func recentProjectPathBreaksEqualCreatedAtByHomeSessionID() {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        func project(_ local: String, home: String) -> Project {
            var project = Project(id: ProjectID(host: Self.host, local: local), name: local, path: "/p/\(local)", isGitRepository: false)
            project.homeSessionID = SessionID(host: Self.host, local: home)
            return project
        }
        let low = project("a", home: "s1")
        let high = project("b", home: "s2")
        #expect(HostBrowser.recentProjectPath(projects: [low, high], createdAt: { _ in at }) == "/p/b")
        #expect(HostBrowser.recentProjectPath(projects: [high, low], createdAt: { _ in at }) == "/p/b")
    }

    @Test func listsFoldersWithRepoConfigAndProjectFlags() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let directory = try HostBrowser(home: tree.home).browse(path: tree.personal.path, projects: [tree.project], recentProjectPath: nil)
        #expect(directory.path == tree.personal.path)
        #expect(directory.parent == tree.home.appending(path: "Code").path)
        #expect(directory.home == tree.home.path)
        #expect(directory.projectID == nil)
        #expect(directory.entries == [
            HostEntry(name: "alias", isRepo: true, projectID: tree.project.id),
            HostEntry(name: "arbor", isRepo: true, projectID: tree.project.id),
            HostEntry(name: "homelab", isRepo: true, hasConfig: true),
            HostEntry(name: "plain"),
        ])
    }

    @Test func placesAndProjectFolders() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let other = Project(id: ProjectID(host: Self.host, local: "x"), name: "x", path: tree.home.appending(path: "Code/x").path, isGitRepository: false)
        let third = Project(id: ProjectID(host: Self.host, local: "y"), name: "y", path: tree.home.appending(path: "Code/y").path, isGitRepository: false)
        let directory = try HostBrowser(home: tree.home).browse(path: nil, projects: [tree.project, other, third], recentProjectPath: nil)
        #expect(directory.places == [tree.home.path, tree.home.appending(path: "Desktop").path])
        #expect(directory.projectFolders == [
            ProjectFolder(path: tree.home.appending(path: "Code").path, count: 2),
            ProjectFolder(path: tree.personal.path, count: 1),
        ])
    }

    @Test func noPathOpensTheRecentProjectsParentElseHome() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let browser = HostBrowser(home: tree.home)
        #expect(try browser.browse(path: nil, projects: [], recentProjectPath: nil).path == tree.home.path)
        #expect(try browser.browse(path: nil, projects: [], recentProjectPath: tree.arbor.path).path == tree.personal.path)
        let gone = tree.home.appending(path: "Gone/project").path
        #expect(try browser.browse(path: nil, projects: [], recentProjectPath: gone).path == tree.home.path)
    }

    @Test func tildeIsTheHostsHomeAndTheCurrentFolderCarriesItsProject() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let browser = HostBrowser(home: tree.home)
        #expect(try browser.browse(path: "~/Code", projects: [], recentProjectPath: nil).path == tree.home.appending(path: "Code").path)
        #expect(try browser.browse(path: tree.arbor.path, projects: [tree.project], recentProjectPath: nil).projectID == tree.project.id)
        #expect(try browser.browse(path: "/", projects: [], recentProjectPath: nil).parent == nil)
    }

    @Test func badPathsAreRefused() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let browser = HostBrowser(home: tree.home)
        let cases: [(String, ProtocolError.Code)] = [
            ("Code", .invalidRequest),
            (tree.home.appending(path: "nope").path, .notFound),
            (tree.personal.appending(path: "notes.txt").path, .invalidRequest),
        ]
        for (path, code) in cases {
            let error = #expect(throws: ProtocolError.self) { try browser.browse(path: path, projects: [], recentProjectPath: nil) }
            #expect(error?.code == code, "\(path)")
        }
    }

    @Test func anUnlistableRecentParentFallsBackToHome() throws {
        let tree = try makeTree()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tree.personal.path)
            tree.temp.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tree.personal.path)
        let directory = try HostBrowser(home: tree.home).browse(path: nil, projects: [], recentProjectPath: tree.arbor.path)
        #expect(directory.path == tree.home.path)
    }

    @Test func anUnreadableChildIsFlagged() throws {
        let tree = try makeTree()
        let plain = tree.personal.appending(path: "plain")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: plain.path)
            tree.temp.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: plain.path)
        let directory = try HostBrowser(home: tree.home).browse(path: tree.personal.path, projects: [], recentProjectPath: nil)
        #expect(directory.entries.first { $0.name == "plain" }?.unreadable == true)
        #expect(directory.entries.first { $0.name == "arbor" }?.unreadable == false)
    }

    @Test func aGitFileMarksAWorktreeCheckoutAsARepo() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let checkout = tree.personal.appending(path: "checkout")
        try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: true)
        try "gitdir: /elsewhere".write(to: checkout.appending(path: ".git"), atomically: true, encoding: .utf8)
        let directory = try HostBrowser(home: tree.home).browse(path: tree.personal.path, projects: [], recentProjectPath: nil)
        #expect(directory.entries.first { $0.name == "checkout" }?.isRepo == true)
    }

    @Test func projectsMatchIgnoringCaseOnACaseInsensitiveVolume() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        guard tree.home.isOnCaseInsensitiveVolume else { return }
        var shouty = tree.project
        shouty.path = tree.arbor.path.uppercased()
        let directory = try HostBrowser(home: tree.home).browse(path: tree.personal.path, projects: [shouty], recentProjectPath: nil)
        #expect(directory.entries.first { $0.name == "arbor" }?.projectID == shouty.id)
    }

    @Test func aRepoSubfolderReportsTheRepoRootAndItsProject() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let deep = tree.arbor.appending(path: "Sources/App")
        try FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        let browser = HostBrowser(home: tree.home)
        let inside = try browser.browse(path: deep.path, projects: [tree.project], recentProjectPath: nil)
        #expect(inside.repository == HostRepository(path: tree.arbor.path, projectID: tree.project.id))
        #expect(inside.projectID == nil)
        let homelab = tree.personal.appending(path: "homelab")
        try FileManager.default.createDirectory(at: homelab.appending(path: "docs"), withIntermediateDirectories: true)
        let notAProject = try browser.browse(path: homelab.appending(path: "docs").path, projects: [tree.project], recentProjectPath: nil)
        #expect(notAProject.repository == HostRepository(path: homelab.path))
    }

    @Test func aRepoRootIsItsOwnRepository() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let directory = try HostBrowser(home: tree.home).browse(path: tree.arbor.path, projects: [tree.project], recentProjectPath: nil)
        #expect(directory.repository == HostRepository(path: tree.arbor.path, projectID: tree.project.id))
    }

    @Test func outsideARepoThereIsNoRepository() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let directory = try HostBrowser(home: tree.home).browse(path: tree.personal.path, projects: [tree.project], recentProjectPath: nil)
        #expect(directory.repository == nil)
    }

    @Test func aGitFileMakesItsFolderTheRepositoryForSubfolders() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let checkout = tree.personal.appending(path: "checkout")
        try FileManager.default.createDirectory(at: checkout.appending(path: "src"), withIntermediateDirectories: true)
        try "gitdir: /elsewhere".write(to: checkout.appending(path: ".git"), atomically: true, encoding: .utf8)
        let directory = try HostBrowser(home: tree.home).browse(path: checkout.appending(path: "src").path, projects: [], recentProjectPath: nil)
        #expect(directory.repository == HostRepository(path: checkout.path))
    }

    /// Desktop/Documents/Downloads under home are privacy-protected: listing home must read nothing inside them (no
    /// `.git`/`.percolator.json` probe), so showing home never raises a privacy prompt. Hence a repo there reads as plain.
    @Test func listingHomeReadsNothingInsideProtectedFolders() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let fm = FileManager.default
        try fm.createDirectory(at: tree.home.appending(path: "Desktop/.git"), withIntermediateDirectories: true)
        try fm.createDirectory(at: tree.home.appending(path: "Documents/.git"), withIntermediateDirectories: true)
        try "{}".write(to: tree.home.appending(path: "Documents/.percolator.json"), atomically: true, encoding: .utf8)
        try fm.createDirectory(at: tree.home.appending(path: "Projects/.git"), withIntermediateDirectories: true)
        let desktopProject = Project(
            id: ProjectID(host: Self.host, local: "desk"), name: "Desktop", path: tree.home.appending(path: "Desktop").path, isGitRepository: true
        )
        let browser = HostBrowser(home: tree.home)
        let home = try browser.browse(path: "~", projects: [desktopProject], recentProjectPath: nil)
        #expect(home.path == tree.home.path)
        #expect(home.entries.first { $0.name == "Desktop" } == HostEntry(name: "Desktop", projectID: desktopProject.id))
        #expect(home.entries.first { $0.name == "Documents" } == HostEntry(name: "Documents"))
        #expect(home.entries.first { $0.name == "Projects" }?.isRepo == true)
        let opened = try browser.browse(path: "~/Desktop", projects: [], recentProjectPath: nil)
        #expect(opened.repository == HostRepository(path: tree.home.appending(path: "Desktop").path))
    }

    @Test func bareTildeIsHomeAndANulPathIsRefused() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let browser = HostBrowser(home: tree.home)
        #expect(try browser.browse(path: "~", projects: [], recentProjectPath: nil).path == tree.home.path)
        #expect(try browser.browse(path: "~/", projects: [], recentProjectPath: nil).path == tree.home.path)
        let error = #expect(throws: ProtocolError.self) {
            try browser.browse(path: tree.home.path + "/\0Code", projects: [], recentProjectPath: nil)
        }
        #expect(error?.code == .invalidRequest)
    }

    @Test func projectFolderTiesSortLikeFinder() {
        func project(_ name: String, _ path: String) -> Project {
            Project(id: ProjectID(host: Self.host, local: name), name: name, path: path, isGitRepository: false)
        }
        let folders = HostBrowser.projectFolders([project("a", "/Code/b10/a"), project("b", "/Code/b2/b"), project("c", "/Code/B1/c")])
        #expect(folders.map(\.path) == ["/Code/B1", "/Code/b2", "/Code/b10"])
    }

    @Test func recentProjectIsTheOneWithTheNewestHome() {
        let older = SessionID(host: Self.host, local: "h1")
        let newer = SessionID(host: Self.host, local: "h2")
        var first = Project(id: ProjectID(host: Self.host, local: "a"), name: "a", path: "/a/a", isGitRepository: false)
        first.homeSessionID = older
        var second = Project(id: ProjectID(host: Self.host, local: "b"), name: "b", path: "/b/b", isGitRepository: false)
        second.homeSessionID = newer
        let dates = [older: Date(timeIntervalSince1970: 1), newer: Date(timeIntervalSince1970: 2)]
        #expect(HostBrowser.recentProjectPath(projects: [second, first], createdAt: { dates[$0] }) == "/b/b")
        #expect(HostBrowser.recentProjectPath(projects: [], createdAt: { dates[$0] }) == nil)
    }

    @Test(arguments: [
        ("/Users/me/Documents", true), ("/Users/me/Documents/Code/app", true), ("/Users/me/Desktop/", true),
        ("/Users/me/downloads/x", true), ("/Users/me/Library/Mobile Documents/com~apple~CloudDocs", true),
        ("/Users/me/Library/Mobile Documents", true), ("/Volumes/USB", true), ("/Volumes/NAS/share/x", true),
        ("/Users/me/Documents2", false), ("/Users/me/Code", false), ("/Users/me", false), ("/Users/me/Library", false),
        ("/Users/other/Documents", false), ("/Volumes", false), ("/", false), ("/Users/me/Code/../Documents", true),
    ])
    func privacyProtectedLocations(path: String, protected: Bool) {
        #expect(HostBrowser.isPrivacyProtected(path, home: "/Users/me") == protected)
    }

    @Test func aTimeoutOnAProtectedFolderSaysMacOSNeedsPermission() async throws {
        let browser = HostBrowser(home: URL(fileURLWithPath: "/Users/me", isDirectory: true))
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        var timeout: (any Error)?
        do {
            _ = try await Deadline.run(seconds: 0.05, timeoutMessage: HostBrowser.timeoutMessage) { gate.wait(); return 1 }
        } catch {
            timeout = error
        }
        let error = try #require(timeout)
        let mapped = browser.explaining(error, path: "~/Documents", recentProjectPath: nil) as? ProtocolError
        #expect(mapped == ProtocolError(code: .permissionDenied, message: HostBrowser.privacyMessage))
        let plain = browser.explaining(error, path: "/Users/me/Code", recentProjectPath: nil) as? ProtocolError
        #expect(plain == ProtocolError(code: .internalError, message: HostBrowser.timeoutMessage))
    }

    @Test func aPrivacyDenialExplainsOnlyOnProtectedLocations() {
        let browser = HostBrowser(home: URL(fileURLWithPath: "/Users/me", isDirectory: true))
        let denied = ProtocolError(code: .permissionDenied, message: "Percolator can't read /x.")
        let privacy = ProtocolError(code: .permissionDenied, message: HostBrowser.privacyMessage)
        #expect(browser.explaining(denied, path: "/Volumes/USB", recentProjectPath: nil) as? ProtocolError == privacy)
        #expect(browser.explaining(denied, path: nil, recentProjectPath: "/Users/me/Desktop/app") as? ProtocolError == privacy)
        #expect(browser.explaining(denied, path: "/Users/me/Code", recentProjectPath: nil) as? ProtocolError == denied)
        let missing = ProtocolError(code: .notFound, message: "No such folder: /Users/me/Documents/x")
        #expect(browser.explaining(missing, path: "/Users/me/Documents/x", recentProjectPath: nil) as? ProtocolError == missing)
        let other = ProtocolError(code: .internalError, message: "Couldn't list it")
        #expect(browser.explaining(other, path: "/Users/me/Documents", recentProjectPath: nil) as? ProtocolError == other)
    }
}
