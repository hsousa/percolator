import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

extension ManagerFixture {
    var sharedFile: URL { repo.appending(path: ".percolator.json") }
    var localFile: URL { repo.appending(path: ".percolator.local.json") }

    /// The file's text, nil when it doesn't exist.
    static func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }

    /// The file parsed as JSON5 (nil when missing).
    static func json(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: .json5Allowed) as? [String: Any]
    }

    /// The dotted key's string in the file (`appearance.tint`), nil when absent.
    static func value(_ key: ProjectSettingKey, in url: URL) -> String? {
        let parts = key.rawValue.split(separator: ".").map(String.init)
        return (json(url)?[parts[0]] as? [String: Any])?[parts[1]] as? String
    }

    func update(
        _ project: Project, _ key: ProjectSettingKey, user: SettingChange? = nil, shared: SettingChange? = nil
    ) async throws -> Project {
        try await manager.updateProjectSetting(UpdateProjectSettingParams(projectID: project.id, key: key, user: user, shared: shared))
    }
}

/// `project.updateSetting`: the UI's action table on both files, the non-git User layer, and every refusal (#248).
@Suite(.timeLimit(.minutes(1))) struct UpdateSettingTests {
    static let tint = ProjectSettingKey.tint

    // MARK: Action table

    @Test func changeAValueWritesTheUserFileOnly() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, Self.tint, user: .set(.string("#abcdef")))
        #expect(ManagerFixture.value(.tint, in: f.localFile) == "#ABCDEF")
        #expect(ManagerFixture.text(f.sharedFile) == nil)
        #expect(updated.settings?[.tint].user == .string("#ABCDEF"))
        #expect(await f.store.project(project.id)?.settings == updated.settings)
    }

    @Test func anImageSizeIsWrittenToEitherLayer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        var updated = try await f.update(project, .imageSize, shared: .set(.string("small")))
        #expect(ManagerFixture.value(.imageSize, in: f.sharedFile) == "small")
        #expect(updated.settings?.imageSize == .small)
        updated = try await f.update(project, .imageSize, user: .set(.string("original")))
        #expect(ManagerFixture.value(.imageSize, in: f.localFile) == "original")
        #expect(updated.settings?.imageSize == .original)
        updated = try await f.update(project, .imageSize, user: .remove, shared: .remove)
        #expect(updated.settings?.imageSize == nil)
    }

    @Test func removeUserLeavesSharedInCharge() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#000002"}}"##, to: ".percolator.json", in: f.repo)
        try GitFixture.write(##"{"version": 1, "appearance": {"tint": "#000001"}}"##, to: ".percolator.local.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, Self.tint, user: .remove)
        #expect(ManagerFixture.value(.tint, in: f.localFile) == nil)
        #expect(ManagerFixture.value(.tint, in: f.sharedFile) == "#000002")
        #expect(updated.settings?[.tint].user == nil)
        #expect(updated.settings?.effectiveTint == "#000002")
    }

    @Test func shareMovesTheValueFromUserToShared() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(##"{"version": 1, "appearance": {"tint": "#000001"}}"##, to: ".percolator.local.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, Self.tint, user: .remove, shared: .set(.string("#000001")))
        #expect(ManagerFixture.value(.tint, in: f.localFile) == nil)
        #expect(ManagerFixture.value(.tint, in: f.sharedFile) == "#000001")
        #expect(ManagerFixture.json(f.sharedFile)?["version"] as? Int == 1)
        #expect(updated.settings?[.tint] == ProjectSettingEntry(shared: .string("#000001"), inherited: .string("#B3122E")))
    }

    @Test func sharedToUserMovesTheValueBack() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"model": "opus"}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .model, user: .set(.string("opus")), shared: .remove)
        #expect(ManagerFixture.value(.model, in: f.localFile) == "opus")
        #expect(ManagerFixture.value(.model, in: f.sharedFile) == nil)
        #expect(updated.settings?[.model] == ProjectSettingEntry(user: .string("opus")))
    }

    @Test func revertToSharedAndResetToDefault() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write(#"{"agent": {"effort": "low"}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        // An edit of a Shared value creates a User override; the committed file is untouched.
        var updated = try await f.update(project, .effort, user: .set(.string("high")))
        #expect(updated.settings?[.effort] == ProjectSettingEntry(user: .string("high"), shared: .string("low")))
        #expect(ManagerFixture.value(.effort, in: f.sharedFile) == "low")
        // Revert to Shared.
        updated = try await f.update(project, .effort, user: .remove)
        #expect(updated.settings?[.effort] == ProjectSettingEntry(shared: .string("low")))
        #expect(ManagerFixture.value(.effort, in: f.localFile) == nil)
        // Reset to Default.
        _ = try await f.update(project, .effort, user: .set(.string("high")))
        updated = try await f.update(project, .effort, user: .remove, shared: .remove)
        #expect(updated.settings?[.effort] == ProjectSettingEntry())
        #expect(ManagerFixture.value(.effort, in: f.localFile) == nil)
        #expect(ManagerFixture.value(.effort, in: f.sharedFile) == nil)
    }

    @Test func iconsAreWrittenAsObjects() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Data([0x89, 0x50]).write(to: f.repo.appending(path: "logo.png"))
        let project = try await f.manager.addProject(path: f.repo.path)
        var updated = try await f.update(project, .icon, user: .set(.icon(.symbol("star.fill"))))
        #expect((ManagerFixture.json(f.localFile)?["appearance"] as? [String: Any])?["icon"] as? [String: String] == ["symbol": "star.fill"])
        #expect(updated.settings?[.icon].user == .icon(.symbol("star.fill")))
        updated = try await f.update(project, .icon, shared: .set(.icon(.image("logo.png"))))
        #expect(updated.settings?[.icon].shared == .icon(.image("logo.png")))
    }

    @Test func editsKeepExistingComments() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let shared = """
        {
          // Our crimson.
          "appearance": {"tint": "#000002"},
          "agent": {"model": "opus"} // keep
        }

        """
        try GitFixture.write(shared, to: ".percolator.json", in: f.repo)
        try GitFixture.write("{\n  // mine\n  \"version\": 1\n}\n", to: ".percolator.local.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, Self.tint, user: .set(.string("#000001")), shared: .set(.string("#000003")))
        let sharedText = try #require(ManagerFixture.text(f.sharedFile))
        #expect(sharedText.contains("// Our crimson.") && sharedText.contains("// keep"))
        #expect(ManagerFixture.value(.tint, in: f.sharedFile) == "#000003")
        #expect(ManagerFixture.text(f.localFile)?.contains("// mine") == true)
        #expect(ManagerFixture.value(.tint, in: f.localFile) == "#000001")
    }

    // MARK: Not a git repository

    @Test func aNonGitProjectKeepsItsUserLayerInProjectJSON() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        var updated = try await f.update(project, Self.tint, user: .set(.string("#00ff00")))
        #expect(updated.userSettings == ProjectUserSettings(tint: "#00FF00"))
        #expect(updated.settings?[.tint].user == .string("#00FF00"))
        updated = try await f.update(project, .model, user: .set(.string("opus")))
        #expect(updated.userSettings == ProjectUserSettings(tint: "#00FF00", model: "opus"))
        updated = try await f.update(project, Self.tint, user: .remove)
        updated = try await f.update(project, .model, user: .remove)
        #expect(updated.userSettings == nil)
        #expect(updated.settings?[.tint].user == nil)
        // Nothing was written into the folder.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        // userSettings is persisted (it's the User layer here); settings aren't.
        _ = try await f.update(project, .effort, user: .set(.string("high")))
        let json = try ProjectSettingsServiceTests.projectJSON(f, project.id)
        #expect(json.contains("userSettings") && !json.contains("\"settings\""))
    }

    // MARK: Refusals

    @Test func unknownProjectNothingToChangeAndSharedOutsideGit() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let ghost = Project(id: ProjectID(host: ManagerFixture.host, local: "ghost"), name: "g", path: "/nowhere", isGitRepository: true)
        await expectAccountError(.notFound) { try await f.update(ghost, Self.tint, user: .remove) }
        let project = try await f.manager.addProject(path: f.repo.path)
        await expectAccountError(.invalidRequest) { try await f.update(project, Self.tint) }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let plain = try await f.manager.addProject(path: folder.path)
        await expectAccountError(.invalidRequest) { try await f.update(plain, Self.tint, shared: .set(.string("#000001"))) }
        #expect(await f.store.project(plain.id)?.userSettings == nil)
    }

    @Test func invalidValuesAreRefusedAndNothingIsWritten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let outside = f.temp.url.appending(path: "outside.png")
        try Data([1]).write(to: outside)
        let project = try await f.manager.addProject(path: f.repo.path)
        await expectAccountError(.invalidTint) { try await f.update(project, Self.tint, user: .set(.string("red"))) }
        await expectAccountError(.invalidTint) { try await f.update(project, Self.tint, shared: .set(.string("#12345"))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .effort, user: .set(.string("huge"))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .permissionMode, shared: .set(.string("yolo"))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .model, user: .set(.string(""))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .imageSize, user: .set(.string("huge"))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .imageSize, shared: .set(.icon(.symbol("star")))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .icon, user: .set(.icon(.symbol("")))) }
        await expectAccountError(.invalidRequest) {
            try await f.update(project, .icon, user: .set(.icon(.symbol(String(repeating: "s", count: 129)))))
        }
        await expectAccountError(.invalidRequest) { try await f.update(project, .icon, user: .set(.icon(.symbol("a\nb")))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .icon, user: .set(.icon(.image("../outside.png")))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .icon, user: .set(.icon(.image("missing.png")))) }
        // Wrong value kind for the key.
        await expectAccountError(.invalidRequest) { try await f.update(project, .icon, user: .set(.string("star"))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, Self.tint, user: .set(.icon(.symbol("star")))) }
        await expectAccountError(.invalidRequest) { try await f.update(project, .model, shared: .set(.icon(.symbol("star")))) }
        // A valid user side doesn't get written when the shared side is invalid.
        await expectAccountError(.invalidTint) {
            try await f.update(project, Self.tint, user: .set(.string("#000001")), shared: .set(.string("nope")))
        }
        #expect(ManagerFixture.text(f.localFile) == nil)
        #expect(ManagerFixture.text(f.sharedFile) == nil)
    }

    @Test func anEffortIsCheckedAgainstTheProjectsProvider() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(project.id) { $0.defaultProvider = ProviderID(rawValue: "nobody") }
        await expectAccountError(.providerUnavailable) { try await f.update(project, .effort, user: .set(.string("high"))) }
        // A clear never needs the provider.
        _ = try await f.update(project, .effort, user: .remove)
    }

    @Test func anInvalidSharedFileIsNeverRewrittenAndStopsTheUserWrite() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write("{ broken", to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        do {
            _ = try await f.update(project, Self.tint, user: .remove, shared: .set(.string("#000001")))
            Issue.record("accepted")
        } catch let error as ProtocolError {
            #expect(error.code == .configFileInvalid)
            #expect(error.message.contains(".percolator.json"))
        }
        #expect(ManagerFixture.text(f.sharedFile) == "{ broken")
        #expect(ManagerFixture.text(f.localFile) == nil)
    }

    @Test func anInvalidLocalFileFailsAfterTheSharedWrite() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try GitFixture.write("[1, 2", to: ".percolator.local.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        do {
            _ = try await f.update(project, Self.tint, user: .remove, shared: .set(.string("#000001")))
            Issue.record("accepted")
        } catch let error as ProtocolError {
            #expect(error.code == .configFileInvalid)
            #expect(error.message.contains(".percolator.local.json"))
        }
        #expect(ManagerFixture.value(.tint, in: f.sharedFile) == "#000001")
        #expect(ManagerFixture.text(f.localFile) == "[1, 2")
        // The settings show the true state of both files.
        #expect(await f.store.project(project.id)?.settings?[.tint].shared == .string("#000001"))
    }

    @Test func theRequestAnswersTheProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        let request = Request.projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .model, user: .set(.string("opus"))))
        guard case .project(let answered) = await handler.handle(request) else { Issue.record("not a project"); return }
        #expect(answered.settings?[.model].user == .string("opus"))
        let invalid = Request.projectUpdateSetting(UpdateProjectSettingParams(projectID: project.id, key: .model))
        guard case .failure(let error) = await handler.handle(invalid) else { Issue.record("accepted"); return }
        #expect(error.code == .invalidRequest)
    }
}
