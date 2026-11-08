import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// A repo config file that is a symbolic link (#248): the daemon never writes through it (`configFileInvalid`, the
/// target untouched; migration keeps the values in `userSettings`), and a linked `.percolator.local.json` is read like
/// a tracked one (gated keys stripped until approved, `localFileTracked`).
@Suite(.timeLimit(.minutes(1))) struct SymlinkedConfigTests {
    static func link(_ file: URL, to target: URL) throws {
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
    }

    static func isLink(_ file: URL) -> Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil
    }

    static func expectRefused(_ body: () async throws -> Void) async {
        do {
            try await body()
            Issue.record("accepted")
        } catch let error as ProtocolError {
            #expect(error.code == .configFileInvalid)
            #expect(error.message.contains("symbolic link"))
        } catch {
            Issue.record("threw \(error)")
        }
    }

    @Test func aSharedWriteRefusesALinkInsideTheRepo() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let real = f.repo.appending(path: "real.json")
        let original = Data("{\n  \"version\": 1\n}\n".utf8)
        try original.write(to: real)
        try Self.link(f.sharedFile, to: real)
        let project = try await f.manager.addProject(path: f.repo.path)
        await Self.expectRefused { _ = try await f.update(project, .tint, shared: .set(.string("#000001"))) }
        #expect(try Data(contentsOf: real) == original)
        #expect(Self.isLink(f.sharedFile))
    }

    @Test func aUserWriteRefusesALinkOutsideTheRepo() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let outside = f.temp.url.appending(path: "outside.json")
        let original = Data("{\n  \"version\": 1\n}\n".utf8)
        try original.write(to: outside)
        try Self.link(f.localFile, to: outside)
        let project = try await f.manager.addProject(path: f.repo.path)
        await Self.expectRefused { _ = try await f.update(project, .tint, user: .set(.string("#000001"))) }
        await Self.expectRefused { _ = try await f.update(project, .tint, user: .remove) }
        #expect(try Data(contentsOf: outside) == original)
        #expect(Self.isLink(f.localFile))
    }

    @Test func aDanglingLinkIsRefusedAndItsTargetNeverCreated() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let nowhere = f.temp.url.appending(path: "nowhere.json")
        let sharedNowhere = f.temp.url.appending(path: "shared-nowhere.json")
        try Self.link(f.localFile, to: nowhere)
        try Self.link(f.sharedFile, to: sharedNowhere)
        let project = try await f.manager.addProject(path: f.repo.path)
        // A dangling local link isn't the person's untracked file: the UI warns.
        #expect(project.settings?.localFileTracked == true)
        await Self.expectRefused { _ = try await f.update(project, .model, user: .set(.string("opus"))) }
        await Self.expectRefused { _ = try await f.update(project, .tint, shared: .set(.string("#000001"))) }
        #expect(!FileManager.default.fileExists(atPath: nowhere.path))
        #expect(!FileManager.default.fileExists(atPath: sharedNowhere.path))
    }

    @Test func aLinkedLocalFilesPermissionModeIsStrippedUntilApproved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let outside = f.temp.url.appending(path: "outside.json")
        try #"{"agent": {"permissionMode": "plan", "model": "opus"}}"#.write(to: outside, atomically: true, encoding: .utf8)
        try Self.link(f.localFile, to: outside)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?.localFileTracked == true)
        #expect(project.settings?[.permissionMode] == ProjectSettingEntry(user: .string("plan"), userApplied: false))
        #expect(project.settings?[.model].userApplied == true)
        #expect(await f.manager.configs.config(for: project).permissionMode == nil)
        let trusted = try await UpdateSettingGuardsTests.approve(f, project)
        #expect(trusted.settings?[.permissionMode].userApplied == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func migrationKeepsTheValuesWhenTheLocalFileIsALink() async throws {
        let l = try await SettingsMigrationTests.Legacy.make(tint: "#abcdef", agentDefaults: AgentSettings(model: "sonnet"))
        defer { l.temp.remove() }
        let outside = l.temp.url.appending(path: "outside.json")
        // The link's file already sets `model`: it still isn't counted as the User layer's (nothing is shadowed).
        let original = Data(#"{"agent": {"model": "other"}}"#.utf8)
        try original.write(to: outside)
        try Self.link(l.localFile, to: outside)
        let project = try await l.start()
        #expect(project.tint == nil && project.agentDefaults == nil)
        #expect(project.userSettings == ProjectUserSettings(tint: "#ABCDEF", model: "sonnet"))
        #expect(try Data(contentsOf: outside) == original)
        #expect(Self.isLink(l.localFile))
    }

    @Test func aUserRemovalWithNothingToFlushLeavesTheExcludeFileAlone() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let exclude = f.repo.appending(path: ".git/info/exclude")
        let before = try? Data(contentsOf: exclude)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .tint, user: .remove)
        #expect((try? Data(contentsOf: exclude)) == before)
        #expect(ManagerFixture.text(f.localFile) == nil)
        // A set still excludes it.
        _ = try await f.update(project, .tint, user: .set(.string("#000001")))
        #expect(GitExclude.contains(entryIn: try String(contentsOf: exclude, encoding: .utf8)))
    }
}
