import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// The detected name and icon of a project (#902): on add, for projects from before, and under what the person sets.
@Suite(.timeLimit(.minutes(1))) struct ProjectIdentityTests {
    private static let detectedName = DetectedName(value: "Goose Alarm", file: "package.json", key: "productName")

    private func fixture(name: Bool = true, icon: Bool = true) async throws -> ManagerFixture {
        let f = try await ManagerFixture.make()
        if name { try Data(#"{"productName": "Goose Alarm"}"#.utf8).write(to: f.repo.appending(path: "package.json")) }
        if icon { try IconFixture.png().write(to: f.repo.appending(path: "logo.png")) }
        return f
    }

    /// A project as an older daemon stored it: nothing detected.
    private func older(_ f: ManagerFixture, name: String = "snout", path: String? = nil, userIcon: ProjectIcon? = nil) async throws -> Project {
        let path = path ?? f.repo.canonicalized.path
        let project = try await f.store.addProject(at: path) {
            Project(
                id: ProjectID(host: ManagerFixture.host), name: name, path: path, isGitRepository: userIcon == nil,
                userSettings: userIcon.map { icon in var settings = ProjectUserSettings(); settings.icon = icon; return settings })
        }
        await f.manager.refreshAllSettings()
        await f.manager.ensureProjectWorkspaces()
        return project
    }

    private func current(_ f: ManagerFixture, _ id: ProjectID) async throws -> Project { try #require(await f.store.project(id)) }

    private func path(_ icon: ResolvedProjectIcon?) -> String? { if case .image(let path, _)? = icon { path } else { nil } }

    // MARK: Add

    @Test func anAddedProjectHasItsNameAndIcon() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.name == "Goose Alarm")
        #expect(path(project.settings?.resolvedIcon) == "logo.png")
        #expect(project.settings?[.icon] == ProjectSettingEntry())
        #expect(project.detected == ProjectDetection(name: Self.detectedName, icon: DetectedIcon(path: "logo.png", kind: .file)))
        #expect(await f.store.workspace(of: project)?.name == "Goose Alarm")
        // Nothing of it in the repo.
        let status = try await GitFixture.git(["status", "--porcelain"], in: f.repo)
        #expect(Set(status.split(separator: "\n").map(String.init)) == ["?? logo.png", "?? package.json"])
    }

    @Test func aProjectWithoutEitherGetsTheTidiedFolderName() async throws {
        let f = try await fixture(name: false, icon: false); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.name == "Snout")
        #expect(project.detected == ProjectDetection(name: DetectedName(value: "Snout")))
        #expect(project.settings?.resolvedIcon == nil)
    }

    @Test func addingAgainChangesNothing() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try Data(#"{"productName": "Other"}"#.utf8).write(to: f.repo.appending(path: "package.json"))
        #expect(try await f.manager.addProject(path: f.repo.path).name == "Goose Alarm")
        #expect(await f.store.projects.map(\.id) == [project.id])
    }

    // MARK: Precedence

    @Test func aSetIconWinsAndResetShowsTheDetectedOneAgain() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        try GitFixture.write(#"{"appearance": {"icon": {"symbol": "star"}}}"#, to: ".percolator.json", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?.resolvedIcon == .symbol("star"))
        #expect(project.detected?.icon?.path == "logo.png")
        #expect(try await f.update(project, .icon, user: .set(.icon(.symbol("hammer")))).settings?.resolvedIcon == .symbol("hammer"))
        #expect(path(try await f.update(project, .icon, user: .remove, shared: .remove).settings?.resolvedIcon) == "logo.png")
    }

    @Test func aGlobalIconShowsOnlyWithoutADetectedOne() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let config = f.paths.root.appending(path: "config.json")
        var global = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: config)) as? [String: Any])
        global["appearance"] = ["icon": ["symbol": "star"]]
        try JSONSerialization.data(withJSONObject: global).write(to: config)
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(path(project.settings?.resolvedIcon) == "logo.png")
        try FileManager.default.removeItem(at: f.repo.appending(path: "logo.png"))
        await f.manager.configFilesChanged(project.id)
        #expect(try await current(f, project.id).settings?.resolvedIcon == .symbol("star"))
    }

    /// Another branch without the file, and back: the path stays watched, so the icon returns.
    @Test func aDetectedIconComesBackWithItsFile() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let logo = f.repo.appending(path: "logo.png")
        try FileManager.default.removeItem(at: logo)
        await f.manager.configFilesChanged(project.id)
        #expect(try await current(f, project.id).settings?.resolvedIcon == nil)
        #expect(await f.manager.projectSettings.iconPaths.matches(project.id, eventPath: f.repo.canonicalized.path + "/logo.png"))
        try IconFixture.png().write(to: logo)
        await f.manager.configFilesChanged(project.id)
        #expect(path(try await current(f, project.id).settings?.resolvedIcon) == "logo.png")
    }

    /// Two checkouts of one app: the second goes by its folder.
    @Test func aNameAnotherProjectHasIsNotTaken() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        _ = try await f.manager.addProject(path: f.repo.path)
        for (folder, existing) in [("snout-two", false), ("snout-three", true)] {
            let copy = f.temp.url.canonicalized.appending(path: folder)
            try FileManager.default.copyItem(at: f.repo, to: copy)
            let id = existing ? try await older(f, name: folder, path: copy.path).id : try await f.manager.addProject(path: copy.path).id
            await f.manager.followIdentities()
            let name = try await current(f, id).name
            #expect(name == ProjectIdentityDetector.tidied(folder))
        }
    }

    @Test func aRenameMakesTheNameThePersons() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        // The same name again is no choice.
        #expect(try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Goose Alarm")).detected?.name == Self.detectedName)
        let renamed = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        #expect(renamed.detected == ProjectDetection(icon: DetectedIcon(path: "logo.png", kind: .file)))
    }

    /// A detected name never names a folder: worktrees stay where the folder's name puts them until the person renames.
    @Test func worktreesGoByTheFolderUntilThePersonNamesTheProject() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let config = await f.manager.configs.config(for: project)
        #expect(try await f.manager.worktreeRoot(for: project, config: config).lastPathComponent == "snout")
        let renamed = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        #expect(try await f.manager.worktreeRoot(for: renamed, config: config).lastPathComponent == "Mine")
    }

    /// An Icon Composer bundle is drawn by the daemon, never imported into the repo.
    @Test func aDetectedBundleIsServedRendered() async throws {
        let f = try await fixture(icon: false); defer { f.temp.remove() }
        let bundle = f.repo.appending(path: "App.icon")
        try FileManager.default.createDirectory(at: bundle.appending(path: "Assets"), withIntermediateDirectories: true)
        try Data(IconComposerRendererTests.layers(#"{ "image-name" : "a.png" }"#).utf8).write(to: bundle.appending(path: "icon.json"))
        try IconFixture.png().write(to: bundle.appending(path: "Assets/a.png"))
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(path(project.settings?.resolvedIcon) == "App.icon")
        let watched = await f.manager.projectSettings.iconPaths.path(for: project.id)
        #expect(watched?.hasSuffix("/App.icon") == true)
        let root = f.repo.canonicalized.path
        for (event, counts) in [("App.icon/Assets/a.png", true), ("App.icon/icon.json", true), ("App.icon", true), ("App.icons/a.png", false), ("x/App.icon/icon.json", false)] {
            #expect(await f.manager.projectSettings.iconPaths.matches(project.id, eventPath: "\(root)/\(event)") == counts, "\(event)")
        }
        let handler = RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
        guard case .projectIconImage(let image) = await handler.handle(.projectIconImage(ProjectIconImageParams(projectID: project.id, pixels: 64))) else {
            Issue.record("expected an image"); return
        }
        #expect(image.type == "png")
        #expect(!FileManager.default.fileExists(atPath: f.repo.appending(path: ".percolator").path))
        try FileManager.default.removeItem(at: bundle.appending(path: "icon.json"))
        await f.manager.configFilesChanged(project.id)
        #expect(try await current(f, project.id).settings?.resolvedIcon == nil)
    }

    // MARK: Projects from before

    @Test func anUntouchedProjectGetsBoth() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let old = try await older(f)
        await f.manager.followIdentities()
        let project = try await current(f, old.id)
        #expect(project.name == "Goose Alarm")
        #expect(project.detected?.name == Self.detectedName)
        #expect(path(project.settings?.resolvedIcon) == "logo.png")
        #expect(await f.store.workspace(of: project)?.name == "Goose Alarm")
        // Kept across a restart.
        await f.store.flush()
        let reloaded = StateStore(paths: f.paths, hub: EventHub())
        try await reloaded.load()
        #expect(await reloaded.project(old.id)?.detected == project.detected)
    }

    @Test func aRenamedProjectKeepsItsNameAndGetsAnIcon() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let old = try await older(f, name: "Mine")
        await f.manager.followIdentities()
        let project = try await current(f, old.id)
        #expect(project.name == "Mine")
        #expect(project.detected == ProjectDetection(icon: DetectedIcon(path: "logo.png", kind: .file)))
        #expect(path(project.settings?.resolvedIcon) == "logo.png")
    }

    @Test func aProjectWithAnIconKeepsItAndGetsAName() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let old = try await older(f, userIcon: .symbol("hammer"))
        await f.manager.followIdentities()
        let project = try await current(f, old.id)
        #expect(project.name == "Goose Alarm")
        #expect(project.detected == ProjectDetection(name: Self.detectedName, icon: DetectedIcon(path: "logo.png", kind: .file)))
        #expect(project.settings?.resolvedIcon == .symbol("hammer"))
    }

    @Test func aRenameWhileTheFilesAreReadWins() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let old = try await older(f)
        await f.manager.onIdentityRead { [manager = f.manager] id in
            _ = try? await manager.renameProject(ProjectRenameParams(projectID: id, name: "Mine"))
        }
        await f.manager.followIdentities()
        let project = try await current(f, old.id)
        #expect(project.name == "Mine")
        #expect(project.detected?.name == nil)
        #expect(project.detected?.icon != nil)
    }

    @Test func aProjectRemovedWhileItsFilesAreReadStaysGone() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let old = try await older(f)
        await f.manager.onIdentityRead { [manager = f.manager] id in
            _ = try? await manager.removeProject(id, removeWorktrees: false, force: true)
        }
        await f.manager.followIdentities()
        #expect(await f.store.project(old.id) == nil)
    }

    @Test func aMissingFolderIsTriedAgainLater() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let away = f.temp.url.canonicalized.appending(path: "away")
        let old = try await older(f, name: "away", path: away.path)
        await f.manager.followIdentities()
        #expect(try await current(f, old.id).detected == nil)
        try FileManager.default.createDirectory(at: away, withIntermediateDirectories: true)
        await f.manager.followIdentities()
        #expect(try await current(f, old.id).name == "Away")
    }

    @Test func aFailedSaveLeavesTheProjectForTheNextStart() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let old = try await older(f)
        await f.store.flush()
        try StateRows.failWrites(f.paths, of: "project")
        await f.manager.followIdentities()
        let project = try await current(f, old.id)
        #expect(project.name == "snout")
        #expect(project.detected == nil)
    }

    // MARK: Following the repo (#1729)

    private func rename(_ f: ManagerFixture, to name: String) throws {
        try Data(#"{"productName": "\#(name)"}"#.utf8).write(to: f.repo.appending(path: "package.json"))
    }

    /// Protocol requests as the app sends them.
    private func resetName(_ f: ManagerFixture, _ id: ProjectID) async -> Response {
        await RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
            .handle(.projectResetName(ProjectTarget(projectID: id)))
    }

    @Test func aChangedNameIsFollowed() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try rename(f, to: "Goose Siren")
        await f.manager.followIdentity(project.id)
        let renamed = try await current(f, project.id)
        #expect(renamed.name == "Goose Siren")
        #expect(renamed.detected?.name == DetectedName(value: "Goose Siren", file: "package.json", key: "productName"))
        #expect(await f.store.workspace(of: renamed)?.name == "Goose Siren")
        // Its worktrees stay where they are.
        #expect(renamed.folderLabel == project.folderLabel)
        try FileManager.default.removeItem(at: f.repo.appending(path: "package.json"))
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id).detected?.name == DetectedName(value: "Snout"))
    }

    @Test func aNameThePersonGaveIsNeverReplaced() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        try rename(f, to: "Goose Siren")
        await f.manager.followIdentity(project.id)
        let after = try await current(f, project.id)
        #expect(after.name == "Mine")
        #expect(after.detected?.name == nil)
    }

    @Test func backToTheAutomaticNameReadsItAgainAndFollows() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        try rename(f, to: "Goose Siren")
        guard case .project(let reset) = await resetName(f, project.id) else { Issue.record("expected the project"); return }
        #expect(reset.name == "Goose Siren")
        #expect(reset.detected?.name?.key == "productName")
        #expect(await f.store.workspace(of: reset)?.name == "Goose Siren")
        try rename(f, to: "Goose Horn")
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id).name == "Goose Horn")
    }

    @Test func aRenameWhileGoingBackToAutomaticWins() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        await f.manager.onIdentityRead { [manager = f.manager] id in
            _ = try? await manager.renameProject(ProjectRenameParams(projectID: id, name: "Newer"))
        }
        _ = await resetName(f, project.id)
        let after = try await current(f, project.id)
        #expect(after.name == "Newer")
        #expect(after.detected?.name == nil)
    }

    @Test func backToTheAutomaticNameIsRefusedWithoutTheFolderOrTheProject() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        try FileManager.default.moveItem(at: f.repo, to: f.temp.url.appending(path: "away"))
        guard case .failure(let error) = await resetName(f, project.id) else { Issue.record("expected a refusal"); return }
        #expect(error.code == .invalidRequest)
        #expect(try await current(f, project.id).name == "Mine")
        guard case .failure(let unknown) = await resetName(f, ProjectID(host: ManagerFixture.host, local: "gone")) else { Issue.record("expected a refusal"); return }
        #expect(unknown.code == .notFound)
    }

    @Test func backToTheAutomaticNameFailsWhenItCantBeSaved() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: project.id, name: "Mine"))
        await f.store.flush()
        try StateRows.failWrites(f.paths, of: "project")
        guard case .failure(let error) = await resetName(f, project.id) else { Issue.record("expected a refusal"); return }
        #expect(error.code == .internalError)
        #expect(try await current(f, project.id).name == "Mine")
    }

    @Test func aNewAndARemovedIconAreFollowed() async throws {
        let f = try await fixture(icon: false); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        #expect(project.settings?.resolvedIcon == nil)
        let logo = f.repo.appending(path: "logo.png"), web = f.repo.appending(path: "public/favicon.png")
        try IconFixture.png().write(to: logo)
        await f.manager.followIdentity(project.id)
        #expect(path(try await current(f, project.id).settings?.resolvedIcon) == "logo.png")
        // A better kind takes over.
        try FileManager.default.createDirectory(at: web.deletingLastPathComponent(), withIntermediateDirectories: true)
        try IconFixture.png().write(to: web)
        await f.manager.followIdentity(project.id)
        #expect(path(try await current(f, project.id).settings?.resolvedIcon) == "public/favicon.png")
        try FileManager.default.removeItem(at: web)
        await f.manager.followIdentity(project.id)
        #expect(path(try await current(f, project.id).settings?.resolvedIcon) == "logo.png")
        try FileManager.default.removeItem(at: logo)
        await f.manager.followIdentity(project.id)
        let without = try await current(f, project.id)
        #expect(without.settings?.resolvedIcon == nil)
        #expect(without.detected?.icon == nil)
    }

    /// The person's icon stays, and going back shows what the repo has by now.
    @Test func aSetIconStaysAndResetShowsTheCurrentOne() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .icon, user: .set(.icon(.symbol("hammer"))))
        try FileManager.default.moveItem(at: f.repo.appending(path: "logo.png"), to: f.repo.appending(path: "new-logo.png"))
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id).settings?.resolvedIcon == .symbol("hammer"))
        #expect(path(try await f.update(project, .icon, user: .remove).settings?.resolvedIcon) == "new-logo.png")
    }

    @Test func onlyTheProjectFolderCounts() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        // Inside the project, where the search would see it, and outside.
        for path in [f.repo.appending(path: "checkouts/two"), f.temp.url.appending(path: "three")] {
            try await GitFixture.git(["worktree", "add", "-b", path.lastPathComponent, path.path], in: f.repo)
            try Data(#"{"productName": "Branch Name"}"#.utf8).write(to: path.appending(path: "package.json"))
            try FileManager.default.createDirectory(at: path.appending(path: "public"), withIntermediateDirectories: true)
            try IconFixture.png().write(to: path.appending(path: "public/favicon.png"))
        }
        try FileManager.default.removeItem(at: f.repo.appending(path: "package.json"))
        await f.manager.followIdentity(project.id)
        let after = try await current(f, project.id)
        #expect(after.name == "Snout")
        #expect(path(after.settings?.resolvedIcon) == "logo.png")
    }

    /// Half a merge and an unmounted disk say nothing about the name.
    @Test func aMergeUnderWayOrAMissingFolderChangesNothing() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let merging = f.repo.appending(path: ".git/MERGE_HEAD")
        try Data().write(to: merging)
        try rename(f, to: "Theirs")
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id) == project)
        try FileManager.default.removeItem(at: merging)
        let away = f.temp.url.appending(path: "away")
        try FileManager.default.moveItem(at: f.repo, to: away)
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id).name == "Goose Alarm")
        try FileManager.default.moveItem(at: away, to: f.repo)
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id).name == "Theirs")
    }

    /// The other checkout's name is free once it goes by another.
    @Test func aTakenNameIsNotFollowed() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let copy = f.temp.url.canonicalized.appending(path: "snout-two")
        try FileManager.default.copyItem(at: f.repo, to: copy)
        let first = try await f.manager.addProject(path: f.repo.path), second = try await f.manager.addProject(path: copy.path)
        await f.manager.followIdentities()
        #expect(try await current(f, first.id).name == "Goose Alarm")
        #expect(try await current(f, second.id).name == "Snout Two")
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: first.id, name: "Mine"))
        await f.manager.followIdentities()
        #expect(try await current(f, second.id).name == "Goose Alarm")
    }

    /// Nothing to publish, nothing sent.
    @Test func anUnchangedProjectPublishesNothing() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let before = try await current(f, project.id), resolved = await f.manager.projectSettings.resolveCount
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id) == before)
        #expect(await f.manager.projectSettings.resolveCount == resolved)
    }

    /// A folder that isn't a git repository is followed too.
    @Test func aPlainFolderIsFollowed() async throws {
        let f = try await ManagerFixture.make(); defer { f.temp.remove() }
        let folder = f.temp.url.canonicalized.appending(path: "plain")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let project = try await f.manager.addProject(path: folder.path)
        #expect(project.name == "Plain")
        try Data(#"{"productName": "Goose Alarm"}"#.utf8).write(to: folder.appending(path: "package.json"))
        let logo = folder.appending(path: "logo.png")
        try IconFixture.png().write(to: logo)
        await f.manager.followIdentity(project.id)
        let after = try await current(f, project.id)
        #expect(after.name == "Goose Alarm")
        #expect(path(after.settings?.resolvedIcon) == "logo.png")
        // New bytes at the same path show too: nothing else watches the file.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: logo.path)
        await f.manager.followIdentity(project.id)
        #expect(try await current(f, project.id).settings?.resolvedIcon != after.settings?.resolvedIcon)
    }

    // MARK: Removed and added again

    @Test func aReAddedProjectKeepsOnlyANameThePersonGave() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        func readd(_ project: Project) async throws -> Project {
            _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
            return try await f.manager.addProject(path: f.repo.path)
        }
        let first = try await f.manager.addProject(path: f.repo.path)
        try Data(#"{"productName": "Goose Siren"}"#.utf8).write(to: f.repo.appending(path: "package.json"))
        let second = try await readd(first)
        #expect(second.name == "Goose Siren")
        #expect(second.detected?.name?.value == "Goose Siren")
        _ = try await f.manager.renameProject(ProjectRenameParams(projectID: second.id, name: "Mine"))
        let third = try await readd(second)
        #expect(third.name == "Mine")
        #expect(third.detected?.name == nil)
        #expect(third.detected?.icon != nil)
    }

    /// Remembered by a daemon from before #902: a name equal to the folder's was never the person's.
    @Test func anOlderRememberedFolderNameIsDetectedAgain() async throws {
        let f = try await fixture(); defer { f.temp.remove() }
        for (stored, expected) in [("snout", "Goose Alarm"), ("Kept", "Kept")] {
            await f.manager.rememberedProjects.remember(
                path: f.repo.canonicalized.path,
                entry: RememberedProjects.Entry(name: stored, trustedConfigHash: nil, defaultAccountID: nil, defaultProvider: nil, removedAt: .now), caseInsensitive: false)
            let project = try await f.manager.addProject(path: f.repo.path)
            #expect(project.name == expected)
            _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
        }
    }
}

private extension SessionManager {
    func onIdentityRead(_ hook: @escaping @Sendable (ProjectID) async -> Void) { afterIdentityRead = hook }
}
