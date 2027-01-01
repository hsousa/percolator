import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Where a cloned or new project goes (#1725).
@Suite(.timeLimit(.minutes(1))) struct ProjectDestinationTests {
    private struct Rig {
        let temp: TempDir
        var home: URL { temp.url.canonicalized }
        var rule: ProjectDestination { ProjectDestination(home: temp.url) }

        init() throws { temp = try TempDir() }

        func folder(_ path: String) throws -> URL {
            let url = home.appending(path: path, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }

        func file(_ path: String) throws { try Data("x".utf8).write(to: home.appending(path: path)) }
        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: home.appending(path: path).path) }
        func state(_ parent: String, _ name: String?) throws -> HostDestination.State { try rule.check(parent: parent, name: name, opened: nil).state }
    }

    @Test func aFreeNameInAFolderIsNewAndNothingIsMade() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let code = try rig.folder("Code")
        let answer = try rig.rule.check(parent: "~/Code", name: "app", opened: nil)
        #expect(answer == HostDestination(path: code.path + "/app", parent: code.path, home: rig.home.path, state: .newFolder))
        #expect(!rig.exists("Code/app"))
        #expect(try rig.rule.check(parent: "~/Code", name: nil, opened: nil).path == code.path)
    }

    @Test func missingParentsAreAllowedAndReported() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let answer = try rig.rule.check(parent: "~/New/Deep/", name: "app", opened: nil)
        #expect(answer.state == .newFolder && answer.createsParent)
        #expect(answer.parent == rig.home.path + "/New/Deep")
        #expect(answer.path == rig.home.path + "/New/Deep/app")
        #expect(!rig.exists("New"))
    }

    @Test func whatIsAlreadyThereDecides() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try rig.folder("Code/empty")
        _ = try rig.folder("Code/full/src")
        _ = try rig.folder("Code/hidden")
        try rig.file("Code/hidden/.DS_Store")
        try rig.file("Code/notes")
        try FileManager.default.createSymbolicLink(atPath: rig.home.path + "/Code/dangling", withDestinationPath: "/nowhere/at/all")
        try FileManager.default.createSymbolicLink(atPath: rig.home.path + "/Code/link", withDestinationPath: rig.home.path + "/Code/empty")
        #expect(try rig.state("~/Code", "empty") == .emptyFolder)
        #expect(try rig.state("~/Code", "full") == .notEmpty)
        #expect(try rig.state("~/Code", "hidden") == .notEmpty, "git refuses a folder with any file in it")
        #expect(try rig.state("~/Code", "notes") == .notAFolder)
        #expect(try rig.state("~/Code", "dangling") == .notAFolder)
        #expect(try rig.rule.check(parent: "~/Code", name: "link", opened: nil).path == rig.home.path + "/Code/empty")
        // A file where a parent folder would be.
        #expect(try rig.state("~/Code/notes", "app") == .notAFolder)
        #expect(try rig.state("~/Code/notes/deeper", "app") == .notAFolder)
    }

    /// #544: about the project's own folder, so one in home is fine; nothing to warn about where none can go.
    @Test func iCloudIsWarnedAboutAndHomeIsAFinePlace() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try rig.folder("Library/Mobile Documents/com~apple~CloudDocs/full/src")
        _ = try rig.folder("Documents")
        try FileManager.default.createSymbolicLink(
            atPath: rig.home.path + "/iCloud", withDestinationPath: rig.home.path + "/Library/Mobile Documents/com~apple~CloudDocs")
        func risk(_ parent: String, _ name: String?, opened: String? = nil, synced: Set<String> = []) throws -> FolderRisk? {
            try ProjectDestination(home: rig.temp.url, syncedHomeFolders: synced).check(parent: parent, name: name, opened: opened).risk
        }
        #expect(try risk("~", "app") == nil)
        #expect(try risk("~", nil) == nil)
        #expect(try risk("~/iCloud", "app") == .iCloud)
        #expect(try risk("~/iCloud", nil) == .iCloud)
        #expect(try risk("~/iCloud", "full") == nil, "taken")
        let drive = "~/Library/Mobile Documents/com~apple~CloudDocs"
        #expect(try risk(drive, "app") == .iCloud, "said before it is looked into")
        #expect(try risk(drive, "a/b") == nil)
        #expect(try risk(drive + "/New", "app", opened: drive) == .iCloud)
        #expect(try risk("~/Documents", "app", synced: ["Documents"]) == .iCloud)
        #expect(try risk("~/Documents", "app", opened: "~/Documents", synced: ["Documents"]) == .iCloud)
        #expect(try risk("~/Documents", "app", opened: "~/Documents") == nil)
    }

    /// An empty home's own folder, named from the one above it.
    @Test func aProjectThatWouldBeHomeIsWarnedAbout() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let answer = try rig.rule.check(parent: rig.home.deletingLastPathComponent().path, name: rig.home.lastPathComponent, opened: nil)
        #expect(answer.state == .emptyFolder && answer.risk == .home)
    }

    /// Looking into Documents can prompt on the host's screen: only once the person opened it or confirms.
    @Test func aGuardedFolderIsLookedIntoOnlyOnceOpened() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let documents = try rig.folder("Documents/full/app").deletingLastPathComponent().deletingLastPathComponent().path
        _ = try rig.folder("Documents/app/src")
        func state(_ parent: String, name: String? = "app", opened: String?) throws -> HostDestination.State {
            try rig.rule.check(parent: parent, name: name, opened: opened).state
        }
        #expect(try state("~/Documents", opened: nil) == .unchecked)
        #expect(try state("~/Documents", opened: "~") == .unchecked, "highlighted in home")
        #expect(try state("~/Documents", name: nil, opened: rig.home.path) == .unchecked)
        #expect(try state("~/Documents/full", opened: "~/Downloads") == .unchecked)
        #expect(try state("~/Documents", name: "a/b", opened: nil) == .invalidName)
        #expect(try state("~/Documents", opened: "~/Documents") == .notEmpty)
        #expect(try state(documents + "/full", opened: documents) == .emptyFolder)
        let answer = try rig.rule.check(parent: documents, name: "app", opened: nil)
        #expect(answer.path == documents + "/app" && answer.parent == documents && !answer.isAvailable)
        #expect(throws: ProtocolError.self) { try rig.rule.claim(parent: "~/Documents", name: "app") }
        #expect(try rig.rule.claim(parent: "~/Documents", name: "new").url.path == documents + "/new")
    }

    @Test func aFolderThatCantBeWrittenIsRefused() throws {
        let rig = try Rig()
        let locked = try rig.folder("Locked/empty").deletingLastPathComponent()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            rig.temp.remove()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        #expect(try rig.state("~/Locked", "app") == .notWritable)
        #expect(try rig.state("~/Locked", nil) == .notWritable)
        #expect(try rig.state("~/Locked/new/deep", "app") == .notWritable)
        #expect(throws: ProtocolError.self) { try rig.rule.claim(parent: "~/Locked", name: "app") }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        let error = #expect(throws: ProtocolError.self) { try rig.state("~/Locked/new", "app") }
        #expect(error?.code == .permissionDenied)
    }

    @Test(arguments: ["", " ", ".", "..", "a/b", "/etc", "a\0b", "a\nb", String(repeating: "x", count: 256)])
    func namesThatCantBeAFolderAreRefused(name: String) throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(try rig.state("~", name) == .invalidName)
        #expect(throws: ProtocolError.self) { try rig.rule.claim(parent: "~", name: name) }
    }

    @Test(arguments: ["my app", "-rf", ".config", "café ☕️", "~"])
    func oddButUsableNamesAreTaken(name: String) throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        #expect(try rig.state("~", name) == .newFolder)
        let claim = try rig.rule.claim(parent: "~", name: name)
        #expect(rig.exists(name))
        claim.release()
        #expect(!rig.exists(name))
    }

    @Test(arguments: ["Code", "", "./x", "/tmp/\0x", "~/missing/../Code"])
    func pathsThatArentAFolderOnTheHostAreRefused(path: String) throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let error = #expect(throws: ProtocolError.self) { try rig.rule.check(parent: path, name: "app", opened: nil) }
        #expect(error?.code == .invalidRequest)
    }

    @Test func aClaimMakesTheParentsAndReleasingRemovesOnlyThose() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try rig.folder("Code")
        let claim = try rig.rule.claim(parent: "~/Code/new/deep", name: "app")
        #expect(claim.url.path == rig.home.path + "/Code/new/deep/app")
        #expect(rig.exists("Code/new/deep/app"))
        claim.release()
        #expect(!rig.exists("Code/new"))
        #expect(rig.exists("Code"))
    }

    @Test func releasingKeepsWhatIsInTheFoldersAndAnEmptyFolderThatWasThere() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let claim = try rig.rule.claim(parent: "~/new", name: "app")
        try rig.file("new/app/work")
        claim.release()
        #expect(rig.exists("new/app/work"))
        _ = try rig.folder("there")
        try rig.rule.claim(parent: "~", name: "there").release()
        #expect(rig.exists("there"))
    }

    /// The folder was free when the person looked and was filled before they confirmed.
    @Test func aClaimChecksAgain() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = try rig.folder("Code")
        #expect(try rig.state("~/Code", "app") == .newFolder)
        _ = try rig.folder("Code/app/src")
        let error = #expect(throws: ProtocolError.self) { try rig.rule.claim(parent: "~/Code", name: "app") }
        #expect(error?.code == .invalidRequest)
        #expect(error?.message.contains("isn't empty") == true)
        #expect(rig.exists("Code/app/src"))
    }

    /// Someone makes a folder between the check and the claim: a parent will do, the project's own won't.
    @Test func aFolderMadeMeanwhileIsUsedOnlyAsAParent() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        func claim(losing lost: String) throws -> ProjectDestination.Claim {
            var rule = rig.rule
            rule.makeFolder = { path in
                _ = mkdir(path, 0o777)
                return path.hasSuffix(lost) ? EEXIST : 0
            }
            return try rule.claim(parent: "~/new", name: "app")
        }
        let taken = try claim(losing: "/new")
        taken.release()
        #expect(rig.exists("new") && !rig.exists("new/app"), "the parent isn't the claim's to remove")
        try FileManager.default.removeItem(at: rig.home.appending(path: "new"))
        let error = #expect(throws: ProtocolError.self) { try claim(losing: "/app") }
        #expect(error?.code == .invalidRequest)
        #expect(rig.exists("new/app"), "someone else's")
    }

    @Test func aClaimThatFailsPartWayLeavesNothing() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        var rule = rig.rule
        rule.makeFolder = { path in path.hasSuffix("/app") ? ENOSPC : mkdir(path, 0o777) }
        #expect(throws: (any Error).self) { try rule.claim(parent: "~/new/deep", name: "app") }
        #expect(!rig.exists("new"))
    }
}
