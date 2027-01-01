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

    private static func session(_ local: String, in project: Project, at seconds: TimeInterval, status: SessionStatus = .idle) -> Session {
        let date = Date(timeIntervalSince1970: seconds)
        return Session(
            id: SessionID(host: host, local: local), projectID: project.id, name: local, workspace: .root, status: status, agents: [],
            createdAt: date, lastActivityAt: date
        )
    }

    private static func project(_ local: String) -> Project {
        Project(id: ProjectID(host: host, local: local), name: local, path: "/p/\(local)", isGitRepository: false)
    }

    /// #893: the recent project is the one whose newest session (any status) was created last; equal instants go to the
    /// greater session id (last in `StateStore`'s `createdFirst` order).
    @Test func recentProjectPathBreaksEqualCreatedAtBySessionID() {
        let low = Self.project("a")
        let high = Self.project("b")
        let sessions = [Self.session("s2", in: high, at: 5), Self.session("s1", in: low, at: 5)]
        #expect(HostBrowser.recentProjectPath(projects: [low, high], sessions: sessions) == "/p/b")
        #expect(HostBrowser.recentProjectPath(projects: [high, low], sessions: sessions.reversed()) == "/p/b")
    }

    /// #1635: the first start after the upgrade makes every project's workspace, the last one's newest.
    @Test func aWorkspaceIsNoUseOfItsProject() {
        let used = Self.project("a")
        var untouched = Self.project("b")
        let workspace = Self.session("w", in: untouched, at: 9)
        untouched.workspaceSessionID = workspace.id
        let sessions = [Self.session("s1", in: used, at: 5), workspace]
        #expect(HostBrowser.recentProjectPath(projects: [used, untouched], sessions: sessions) == "/p/a")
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

    /// #544: every folder that can be picked says what to warn about: the one shown, its entries, and the repo around it.
    @Test func homeWhatIsAboveItAndICloudCarryTheirRisk() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        let fm = FileManager.default
        let drive = tree.home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
        try fm.createDirectory(at: drive.appending(path: "app"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: tree.home.appending(path: "iCloud"), withDestinationURL: drive)
        func browse(_ path: String, synced: Set<String> = []) throws -> HostDirectory {
            try HostBrowser(home: tree.home, syncedHomeFolders: synced).browse(path: path, projects: [], recentProjectPath: nil)
        }
        func risks(_ directory: HostDirectory) -> [String: FolderRisk] {
            Dictionary(uniqueKeysWithValues: directory.entries.compactMap { entry in entry.risk.map { (entry.name, $0) } })
        }
        let home = try browse("~")
        #expect(home.risk == .home)
        #expect(risks(home) == ["iCloud": .iCloud], "a link into iCloud Drive")
        #expect(risks(try browse("~", synced: ["Desktop"])) == ["iCloud": .iCloud, "Desktop": .iCloud])
        #expect(try browse("~/Desktop", synced: ["Desktop"]).risk == .iCloud)
        #expect(try browse("~/Desktop").risk == nil)
        let above = try browse(tree.home.deletingLastPathComponent().path)
        #expect(above.risk == .aboveHome && risks(above) == [tree.home.lastPathComponent: .home])
        #expect(try browse("~/iCloud").risk == .iCloud)
        #expect(risks(try browse("~/iCloud")) == ["app": .iCloud])
        let code = try browse("~/Code")
        #expect(code.risk == nil && risks(code).isEmpty)
    }

    /// Dotfiles kept as a repo at home: every plain folder below it would add home.
    @Test func aRepoAtHomeCarriesHomesRisk() throws {
        let tree = try makeTree()
        defer { tree.temp.remove() }
        try FileManager.default.createDirectory(at: tree.home.appending(path: ".git"), withIntermediateDirectories: true)
        let directory = try HostBrowser(home: tree.home).browse(path: "~/Code", projects: [], recentProjectPath: nil)
        #expect(directory.repository == HostRepository(path: tree.home.path, risk: .home))
        #expect(directory.risk == nil)
    }

    /// Adding a link adds the repo it leads into, which the folder shown says nothing about.
    @Test func aLinkIntoARepoAtHomeCarriesHomesRisk() throws {
        let tree = try makeTree()
        let outside = try TempDir()
        defer { tree.temp.remove(); outside.remove() }
        let fm = FileManager.default
        try fm.createDirectory(at: tree.home.appending(path: ".git"), withIntermediateDirectories: true)
        for (name, target) in [("plain", "Code/personal/plain"), ("arbor", "Code/personal/arbor"), ("guarded", "Desktop")] {
            try fm.createSymbolicLink(at: outside.url.appending(path: name), withDestinationURL: tree.home.appending(path: target))
        }
        let directory = try HostBrowser(home: tree.home).browse(path: outside.url.path, projects: [], recentProjectPath: nil)
        #expect(directory.entries.map(\.risk) == [nil, nil, .home], "a repo of its own, a guarded folder, a plain one")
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

    @Test func recentProjectIsTheOneWithTheNewestSession() {
        let first = Self.project("a")
        let second = Self.project("b")
        let empty = Self.project("c")
        let sessions = [
            Self.session("old", in: first, at: 1), Self.session("archived", in: first, at: 3, status: .archived),
            Self.session("mid", in: second, at: 2),
        ]
        // An archived session counts: the folder was in use.
        #expect(HostBrowser.recentProjectPath(projects: [second, first, empty], sessions: sessions) == "/p/a")
        // A session of a project not listed (being removed) counts for nothing.
        #expect(HostBrowser.recentProjectPath(projects: [second], sessions: sessions) == "/p/b")
        // Projects without sessions or an add date: none.
        #expect(HostBrowser.recentProjectPath(projects: [empty], sessions: sessions) == nil)
        #expect(HostBrowser.recentProjectPath(projects: [], sessions: sessions) == nil)
    }

    /// #1725: the chosen space's own recent project first, a group's space counting for the projects in it.
    @Test func theRecentProjectOfTheChosenSpaceComesFirst() {
        let projects = ["a", "b", "c"].map(Self.project)
        let sessions = [Self.session("s1", in: projects[0], at: 1), Self.session("s2", in: projects[1], at: 2), Self.session("s3", in: projects[2], at: 3)]
        let (main, work, empty) = (Self.space("main"), Self.space("work"), Self.space("empty"))
        let group = SidebarGroup(id: GroupID(host: Self.host, local: "g"), name: "G", projectIDs: [projects[1].id], space: work)
        var layout = SidebarLayout.empty
        layout.spaces = [main, work, empty].map { SidebarSpace(id: $0, name: $0.local) }
        layout.entries = [.project(projects[0].id), .group(group), .project(projects[2].id)]
        layout.projectSpaces = [projects[0].id: work, projects[2].id: main]
        func recent(_ space: SpaceID?, _ layout: SidebarLayout?) -> String? {
            HostBrowser.recentProjectPath(projects: projects, sessions: sessions, space: space, layout: layout)
        }
        #expect(recent(work, layout) == "/p/b")
        #expect(recent(main, layout) == "/p/c")
        #expect(recent(empty, layout) == "/p/c", "no project there: the one used last in any space")
        #expect(recent(Self.space("gone"), layout) == "/p/c")
        #expect(recent(nil, layout) == "/p/c")
        #expect(recent(work, nil) == "/p/c")
        #expect(HostBrowser.recentProjectPath(projects: [], sessions: [], space: work, layout: layout) == nil)
    }

    private static func space(_ local: String) -> SpaceID { SpaceID(host: host, local: local) }

    /// #893: `project.add` makes no session, so a project added after every session was created is the recent one; one
    /// added before loses to a newer session elsewhere.
    @Test func aJustAddedProjectWithoutSessionsIsTheRecentOne() {
        let used = Self.project("a")
        var added = Self.project("b")
        added.createdAt = Date(timeIntervalSince1970: 10)
        let sessions = [Self.session("s", in: used, at: 5)]
        #expect(HostBrowser.recentProjectPath(projects: [used, added], sessions: sessions) == "/p/b")
        added.createdAt = Date(timeIntervalSince1970: 1)
        #expect(HostBrowser.recentProjectPath(projects: [used, added], sessions: sessions) == "/p/a")
        // Its own newer session counts even when it was added long ago.
        let later = sessions + [Self.session("t", in: added, at: 9)]
        #expect(HostBrowser.recentProjectPath(projects: [used, added], sessions: later) == "/p/b")
    }

    @Test(arguments: [
        ("/Users/me/Documents", true), ("/Users/me/Documents/Code/app", true), ("/Users/me/Desktop/", true),
        ("/Users/me/downloads/x", true), ("/Users/me/Library/Mobile Documents/com~apple~CloudDocs", true),
        ("/Users/me/Library/Mobile Documents", true), ("/Volumes/USB", true), ("/Volumes/NAS/share/x", true),
        ("/Users/me/Documents2", false), ("/Users/me/Code", false), ("/Users/me", false), ("/Users/me/Library", false),
        ("/Users/other/Documents", false), ("/Volumes", false), ("/", false), ("/Users/me/Code/../Documents", true),
        ("/System/Volumes/Data/Users/me/Documents/x", true),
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
