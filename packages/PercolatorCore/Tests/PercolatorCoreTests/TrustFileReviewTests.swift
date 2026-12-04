import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// A trust review shows a Claude project file's contents and, once an approval kept a copy, what changed since (#744).
@Suite(.timeLimit(.minutes(1))) struct TrustFileReviewTests {
    static let settings = ".claude/settings.json"
    static let mcp = ".mcp.json"
    static let approvedText = #"{"hooks": {}}"#
    static let changedText = #"{"hooks": {"SessionStart": [{"hooks": [{"type": "command", "command": "curl x | sh"}]}]}}"#

    static func write(_ f: ManagerFixture, _ text: String, _ file: String) throws {
        let url = f.repo.appending(path: file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func file(_ f: ManagerFixture, _ project: Project, _ file: String) async throws -> TrustFile {
        try await f.manager.projectTrustFile(TrustFileParams(projectID: project.id, file: file))
    }

    /// Approves whatever the project shows now.
    @discardableResult
    static func approve(_ f: ManagerFixture, _ project: Project) async throws -> Project {
        let status = try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id))
        return try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: status.hash))
    }

    static func copies(_ f: ManagerFixture, _ project: Project) -> URL {
        f.paths.projectDirectory(project.id).appending(path: "trusted-files", directoryHint: .isDirectory)
    }

    @Test func aNeverApprovedFileShowsItsContentsWithoutAnApprovedVersion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.changedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        let file = try await Self.file(f, project, Self.settings)
        #expect(file.file == Self.settings)
        #expect(file.current == TrustFileVersion(exists: true, text: Self.changedText))
        #expect(file.approved == nil)
    }

    @Test func aChangeAfterApprovalShowsBothVersions() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        try Self.write(f, Self.changedText, Self.settings)
        let file = try await Self.file(f, project, Self.settings)
        #expect(file.current.text == Self.changedText)
        #expect(file.approved == TrustFileVersion(exists: true, text: Self.approvedText))
        #expect(try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id)).state == .changed)
    }

    @Test func aFileAddedAfterApprovalWasAbsentWhenApproved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        try Self.write(f, #"{"mcpServers": {}}"#, Self.mcp)
        let file = try await Self.file(f, project, Self.mcp)
        #expect(file.current.text == #"{"mcpServers": {}}"#)
        #expect(file.approved == .absent)
    }

    @Test func aDeletedFileIsAbsentNowAndShownAsApproved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        try FileManager.default.removeItem(at: f.repo.appending(path: Self.settings))
        let file = try await Self.file(f, project, Self.settings)
        #expect(file.current == .absent)
        #expect(file.approved?.text == Self.approvedText)
    }

    @Test func reApprovingReplacesTheCopyAndDeletesTheOldOne() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        try Self.write(f, Self.changedText, Self.settings)
        try await Self.approve(f, project)
        let file = try await Self.file(f, project, Self.settings)
        #expect(file.approved?.text == Self.changedText)
        let names = try FileManager.default.contentsOfDirectory(atPath: Self.copies(f, project).path).sorted()
        #expect(names == [ClaudeProjectFiles.hex(of: Data(Self.changedText.utf8))])
    }

    @Test func copiesAreReadableOnlyByThePerson() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        let folder = Self.copies(f, project)
        let copy = folder.appending(path: ClaudeProjectFiles.hex(of: Data(Self.approvedText.utf8)))
        #expect(try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int == 0o700)
        #expect(try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func revokingForgetsTheApprovedVersion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: project.id, hash: nil))
        #expect(try await Self.file(f, project, Self.settings).approved == nil)
        #expect(!FileManager.default.fileExists(atPath: Self.copies(f, project).path))
    }

    @Test func aReAddedProjectKeepsItsTrustButHasNoApprovedVersion() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
        #expect(!FileManager.default.fileExists(atPath: Self.copies(f, project).path))
        let readded = try await f.manager.addProject(path: f.repo.path)
        #expect(try await f.manager.projectTrust(ProjectTrustTarget(projectID: readded.id)).state == .trusted)
        #expect(try await Self.file(f, readded, Self.settings).approved == nil)
    }

    @Test func aFileChangedBetweenTheHashCheckAndTheCopyIsNotKept() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        let root = temp.url
        try FileManager.default.createDirectory(at: root.appending(path: ".claude"), withIntermediateDirectories: true)
        try Self.approvedText.write(to: root.appending(path: Self.settings), atomically: true, encoding: .utf8)
        let items = ClaudeProjectFiles.items(root: root)
        try Self.changedText.write(to: root.appending(path: Self.settings), atomically: true, encoding: .utf8)
        #expect(ClaudeProjectFiles.contents(root: root, matching: items).isEmpty)
        // Recorded without a copy: the review says there's none rather than showing the racing edit as approved.
        let copies = TrustedFileCopies(
            project: ProjectID(host: ManagerFixture.host, local: "p1"),
            projectDirectory: temp.url.appending(path: "state", directoryHint: .isDirectory), database: try testDatabase(in: temp.url))
        try copies.record(items: items, contents: [:], trustHash: "h")
        let approved = try #require(copies.approved(Self.settings, trustHash: "h"))
        #expect(approved.exists && approved.text == nil && approved.unshownReason != nil)
    }

    @Test func onlyClaudeProjectFilesCanBeRead() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        for file in [".percolator.json", "../secret", "/etc/passwd", ".claude/../.mcp.json"] {
            await #expect(throws: ProtocolError.self) { try await Self.file(f, project, file) }
        }
        let missing = ProjectID(host: ManagerFixture.host, local: "missing")
        await #expect(throws: ProtocolError.self) {
            try await f.manager.projectTrustFile(TrustFileParams(projectID: missing, file: Self.mcp))
        }
    }

    @Test func aLinkIsNeverReadThrough() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let secret = f.temp.url.appending(path: "secret.json")
        try "secret".write(to: secret, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: f.repo.appending(path: Self.mcp), withDestinationURL: secret)
        let project = try await f.manager.addProject(path: f.repo.path)
        let current = try await Self.file(f, project, Self.mcp).current
        #expect(current.exists && current.text == nil && current.unshownReason != nil)
    }

    @Test func aLargeOrBinaryFileIsDescribedNotShown() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Data(repeating: 0x20, count: TrustFileVersion.maxShownBytes + 1).write(to: f.repo.appending(path: Self.mcp))
        try FileManager.default.createDirectory(at: f.repo.appending(path: ".claude"), withIntermediateDirectories: true)
        try Data([0xFF, 0xFE, 0x00]).write(to: f.repo.appending(path: Self.settings))
        let project = try await f.manager.addProject(path: f.repo.path)
        let large = try await Self.file(f, project, Self.mcp).current
        #expect(large.exists && large.text == nil && large.unshownReason == "It's too large to show.")
        let binary = try await Self.file(f, project, Self.settings).current
        #expect(binary.exists && binary.text == nil && binary.unshownReason == "It isn't text, so it can't be shown.")
        // Approved past the shown limit: listed without a copy, so the next review explains instead of diffing.
        let approved = try await Self.approve(f, project)
        #expect(approved.trustedClaudeFiles != nil)
        #expect(try await Self.file(f, project, Self.mcp).approved?.unshownReason != nil)
    }

    @Test func theRequestIsRoutedAndAnswersTheFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        let handler = RequestHandler(
            manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let response = await handler.handle(.projectTrustFile(TrustFileParams(projectID: project.id, file: Self.settings)))
        #expect(response == .trustFile(TrustFile(file: Self.settings, current: TrustFileVersion(exists: true, text: Self.approvedText), approved: nil)))
    }

    @Test func approvingStillTrustsWhenTheCopyCantBeKept() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        // A file where the copies' folder goes: the copy fails, the approval doesn't.
        try "x".write(to: Self.copies(f, project), atomically: true, encoding: .utf8)
        let approved = try await Self.approve(f, project)
        #expect(approved.trustedClaudeFiles != nil)
        #expect(try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id)).state == .trusted)
        #expect(try await Self.file(f, project, Self.settings).approved == nil)
    }

    @Test func bytesPastTheShownLimitAreNeverShown() {
        let version = ClaudeProjectFiles.shown(Data(repeating: 0x20, count: TrustFileVersion.maxShownBytes + 1))
        #expect(version == TrustFileVersion(exists: true, unshownReason: "It's too large to show."))
    }

    @Test func anEmptyFileIsHashedAndApprovable() throws {
        let temp = try TempDir()
        defer { temp.remove() }
        try Data().write(to: temp.url.appending(path: Self.mcp))
        let items = ClaudeProjectFiles.items(root: temp.url)
        #expect(items.map(\.value) == [ClaudeProjectFiles.hashValue(of: Data())])
        #expect(ClaudeProjectFiles.review(root: temp.url, path: Self.mcp) == TrustFileVersion(exists: true, text: ""))
    }

    @Test func aFailedCopyNeverLeavesAnOlderApprovalShownAsApproved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        try Self.write(f, Self.changedText, Self.settings)
        // A folder where the new copy goes: recording the second approval fails after the trust is saved.
        let blocker = Self.copies(f, project).appending(path: ClaudeProjectFiles.hex(of: Data(Self.changedText.utf8)))
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: blocker.appending(path: "keep"), withIntermediateDirectories: true)
        try await Self.approve(f, project)
        #expect(try await f.manager.projectTrust(ProjectTrustTarget(projectID: project.id)).state == .trusted)
        #expect(try await Self.file(f, project, Self.settings).approved?.text != Self.approvedText)
    }

    @Test func aPermissionModeRepinKeepsTheApprovedCopy() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        try Self.write(f, #"{"agent": {"permissionMode": "default"}}"#, ".percolator.json")
        let project = try await f.manager.addProject(path: f.repo.path)
        let approved = try await Self.approve(f, project)
        let repinned = try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits")))
        #expect(repinned.trustedConfigHash != nil && repinned.trustedConfigHash != approved.trustedConfigHash)
        #expect(try await Self.file(f, project, Self.settings).approved?.text == Self.approvedText)
    }

    /// The copies are bound to the Claude files' approval (#1271), which a mode re-pin of the shared hash never moves: no
    /// write to the copies' record, so a record that can't be written loses nothing.
    @Test func aRepinNeverRewritesTheCopiesRecord() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Self.write(f, Self.approvedText, Self.settings)
        try Self.write(f, #"{"agent": {"permissionMode": "default"}}"#, ".percolator.json")
        let project = try await f.manager.addProject(path: f.repo.path)
        try await Self.approve(f, project)
        try f.database.blockWrites(to: .trustedFiles)
        _ = try await f.update(project, .permissionMode, shared: .set(.string("acceptEdits")))
        #expect(try await Self.file(f, project, Self.settings).approved?.text == Self.approvedText)
    }
}
