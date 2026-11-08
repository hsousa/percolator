import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.iconImage` / `project.importIcon` through the handler, and the exclude sync of `project.updateSetting` (#133).
@Suite(.timeLimit(.minutes(1))) struct ProjectIconRequestTests {
    func handler(_ f: ManagerFixture) -> RequestHandler {
        RequestHandler(manager: f.manager, store: f.store, agents: f.agents, terminals: f.terminals, hostID: ManagerFixture.host, gate: .test)
    }

    func exclude(_ f: ManagerFixture) -> String {
        (try? String(contentsOf: f.repo.appending(path: ".git/info/exclude"), encoding: .utf8)) ?? ""
    }

    @Test func anUnknownProjectIsNotFound() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let missing = ProjectID(host: ManagerFixture.host, local: "nope")
        let requests: [Request] = [
            .projectIconImage(ProjectIconImageParams(projectID: missing)),
            .projectImportIcon(ImportProjectIconParams(projectID: missing, data: IconImageStoreTests.png, ext: "png")),
            .projectIconCandidates(ProjectIconCandidatesParams(projectID: missing)),
            .projectIconImage(ProjectIconImageParams(projectID: missing, path: "logo.png")),
            .projectImportIcon(ImportProjectIconParams(projectID: missing, data: Data(), ext: "png", sourcePath: "x.icon"))
        ]
        for request in requests {
            guard case .failure(let error) = await handler(f).handle(request) else { Issue.record("expected failure"); continue }
            #expect(error.code == .notFound)
        }
    }

    @Test func anImageIconIsServedLocallyAndOverARemoteConnection() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try IconImageStoreTests.png.write(to: f.repo.appending(path: "logo.png"))
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .icon, user: .set(.icon(.image("logo.png"))))
        let request = Request.projectIconImage(ProjectIconImageParams(projectID: project.id))
        guard case .projectIconImage(let local) = await handler(f).handle(request) else { Issue.record("expected image"); return }
        #expect(local.data == IconImageStoreTests.png)
        #expect(local.type == "png")
        guard case .projectIconImage(let remote) = await handler(f).handle(request, connection: UUID(), isRemote: true) else {
            Issue.record("expected image"); return
        }
        #expect(remote == local)
    }

    @Test func importWritesTheFileWithoutChangingSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let request = Request.projectImportIcon(ImportProjectIconParams(projectID: project.id, data: IconImageStoreTests.png, ext: "PNG"))
        guard case .projectIconImported(let result) = await handler(f).handle(request, connection: UUID(), isRemote: true) else {
            Issue.record("expected imported"); return
        }
        #expect(result.path == ".percolator/icon.png")
        #expect(FileManager.default.fileExists(atPath: f.repo.appending(path: result.path).path))
        #expect(await f.store.project(project.id)?.settings?[.icon].user == nil)
        let bad = Request.projectImportIcon(ImportProjectIconParams(projectID: project.id, data: Data("x".utf8), ext: "png"))
        guard case .failure(let error) = await handler(f).handle(bad) else { Issue.record("expected failure"); return }
        #expect(error.code == .invalidRequest)
    }

    /// A teammate's committed icon that `.percolator.json` names is never deleted or overwritten by a personal import:
    /// the import goes to `icon.local.<ext>` (same extension and another), and only untracked, unreferenced icons go.
    @Test func importKeepsATrackedSharedIcon() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let shared = f.repo.appending(path: ".percolator/icon.png")
        try FileManager.default.createDirectory(at: shared.deletingLastPathComponent(), withIntermediateDirectories: true)
        try IconImageStoreTests.png.write(to: shared)
        try GitFixture.write(#"{"appearance": {"icon": {"image": ".percolator/icon.png"}}}"#, to: ".percolator.json", in: f.repo)
        try await GitFixture.commitAll("icon", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let send = { (data: Data, ext: String) async -> String? in
            let request = Request.projectImportIcon(ImportProjectIconParams(projectID: project.id, data: data, ext: ext))
            guard case .projectIconImported(let result) = await self.handler(f).handle(request) else { return nil }
            return result.path
        }
        let mine = IconImageStoreTests.png + Data([7])
        #expect(await send(mine, "png") == ".percolator/icon.local.png")
        #expect(try Data(contentsOf: shared) == IconImageStoreTests.png)
        #expect(try Data(contentsOf: f.repo.appending(path: ".percolator/icon.local.png")) == mine)
        #expect(await send(IconImageStoreTests.jpeg, "jpg") == ".percolator/icon.local.jpg")
        #expect(try Data(contentsOf: shared) == IconImageStoreTests.png)
        #expect(!FileManager.default.fileExists(atPath: f.repo.appending(path: ".percolator/icon.local.png").path))
    }

    /// Only git-tracked counts (no Shared reference): the tracked file stays, the import goes beside it.
    @Test func importKeepsATrackedIconTheSharedLayerDoesNotName() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let tracked = f.repo.appending(path: ".percolator/icon.svg")
        try FileManager.default.createDirectory(at: tracked.deletingLastPathComponent(), withIntermediateDirectories: true)
        try IconImageStoreTests.svg.write(to: tracked)
        try await GitFixture.commitAll("icon", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let request = Request.projectImportIcon(ImportProjectIconParams(projectID: project.id, data: IconImageStoreTests.png, ext: "png"))
        guard case .projectIconImported(let result) = await handler(f).handle(request) else { Issue.record("expected imported"); return }
        #expect(result.path == ".percolator/icon.local.png")
        #expect(FileManager.default.fileExists(atPath: tracked.path))
    }

    @Test func excludeFollowsTheUserLayerIcon() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try IconImageStore().importImage(root: f.repo, data: IconImageStoreTests.png, ext: "png")
        let project = try await f.manager.addProject(path: f.repo.path)
        let image = ProjectSettingValue.icon(.image(".percolator/icon.png"))
        _ = try await f.update(project, .icon, user: .set(image))
        #expect(exclude(f).contains(GitExclude.iconEntry))
        // Moving it to Shared (User removed) makes it committable.
        _ = try await f.update(project, .icon, user: .remove, shared: .set(image))
        #expect(!exclude(f).contains(GitExclude.iconEntry))
        // Back to User.
        _ = try await f.update(project, .icon, user: .set(image), shared: .remove)
        #expect(exclude(f).contains(GitExclude.iconEntry))
        // Changed away from the imported file (symbol, Reset): the private file is still there, so it stays excluded.
        _ = try await f.update(project, .icon, user: .set(.icon(.symbol("star"))))
        #expect(exclude(f).contains(GitExclude.iconEntry))
        _ = try await f.update(project, .icon, user: .remove, shared: .remove)
        #expect(exclude(f).contains(GitExclude.iconEntry))
        // No icon file left: the entry goes.
        try FileManager.default.removeItem(at: f.repo.appending(path: ".percolator/icon.png"))
        _ = try await f.update(project, .icon, user: .set(.icon(.symbol("star"))))
        #expect(!exclude(f).contains(GitExclude.iconEntry))
    }

    /// Shared naming any `.percolator/icon.*` drops the entry (that file must be committable), whatever the User side.
    @Test func aSharedIconPathDropsTheEntryEvenWithAUserSymbol() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        _ = try IconImageStore().importImage(root: f.repo, data: IconImageStoreTests.png, ext: "png")
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .icon, user: .set(.icon(.image(".percolator/icon.png"))))
        #expect(exclude(f).contains(GitExclude.iconEntry))
        _ = try await f.update(project, .icon, user: .set(.icon(.symbol("star"))), shared: .set(.icon(.image(".percolator/icon.png"))))
        #expect(!exclude(f).contains(GitExclude.iconEntry))
    }

    // MARK: Search

    private func writeBundle(_ path: String, in root: URL, json: String? = nil) throws {
        let bundle = root.appending(path: path)
        try FileManager.default.createDirectory(at: bundle.appending(path: "Assets"), withIntermediateDirectories: true)
        try Data((json ?? IconComposerRendererTests.layers(#"{ "image-name" : "a.png" }"#)).utf8).write(to: bundle.appending(path: "icon.json"))
        try IconFixture.png(width: 16, height: 16).write(to: bundle.appending(path: "Assets/a.png"))
    }

    private func failureCode(_ f: ManagerFixture, _ request: Request) async -> ProtocolError.Code? {
        guard case .failure(let error) = await handler(f).handle(request) else { return nil }
        return error.code
    }

    @Test func candidatesAreListedLocallyAndOverARemoteConnection() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try IconImageStoreTests.png.write(to: f.repo.appending(path: "logo.png"))
        try writeBundle("resources/App.icon", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        let request = Request.projectIconCandidates(ProjectIconCandidatesParams(projectID: project.id))
        guard case .projectIconCandidates(let local) = await handler(f).handle(request) else { Issue.record("expected candidates"); return }
        #expect(local.candidates.map(\.path) == ["resources/App.icon", "logo.png"])
        #expect(local.candidates.map(\.kind) == [.iconComposer, .file])
        guard case .projectIconCandidates(let remote) = await handler(f).handle(request, connection: UUID(), isRemote: true) else {
            Issue.record("expected candidates"); return
        }
        #expect(remote == local)
    }

    @Test func iconImageWithAPathFollowsTheImageRulesAndRendersBundles() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try IconImageStoreTests.png.write(to: f.repo.appending(path: "logo.png"))
        try Data(repeating: 0x89, count: ConfigLoader.maxIconImageBytes + 1).write(to: f.repo.appending(path: "big.png"))
        try writeBundle("App.icon", in: f.repo)
        try writeBundle("Bad.icon", in: f.repo, json: "{")
        let outside = f.temp.url.appending(path: "outside.png")
        try IconImageStoreTests.png.write(to: outside)
        try FileManager.default.createSymbolicLink(atPath: f.repo.appending(path: "escape.png").path, withDestinationPath: outside.path)
        let project = try await f.manager.addProject(path: f.repo.path)
        func image(_ path: String) -> Request { .projectIconImage(ProjectIconImageParams(projectID: project.id, path: path)) }

        guard case .projectIconImage(let file) = await handler(f).handle(image("logo.png")) else { Issue.record("expected image"); return }
        #expect(file.data == IconImageStoreTests.png)
        #expect(file.type == "png")
        #expect(file.token.hasPrefix("logo.png:"))
        guard case .projectIconImage(let rendered) = await handler(f).handle(image("App.icon"), connection: UUID(), isRemote: true) else {
            Issue.record("expected image"); return
        }
        #expect(rendered.type == "png")
        #expect(IconFixture.size(of: rendered.data)?.width == 1024)
        #expect(rendered.token.hasPrefix("App.icon:"))
        for path in ["../outside.png", "escape.png", "big.png", "Bad.icon", "gone.png", "/etc/hosts", "logo.txt"] {
            #expect(await failureCode(f, image(path)) == .notFound, "\(path)")
        }
    }

    /// `pixels` answers a cached PNG thumbnail for the resolved icon, a candidate file and a rendered bundle (token = the
    /// source's); removing the project deletes its cache folder.
    @Test func pixelsAnswerThumbnailsAndRemovalDropsTheCache() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let noise = IconFixture.noisePNG(side: 400)
        try noise.write(to: f.repo.appending(path: "logo.png"))
        try writeBundle("App.icon", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .icon, user: .set(.icon(.image("logo.png"))))
        func image(_ path: String?, _ pixels: Int?) -> Request {
            .projectIconImage(ProjectIconImageParams(projectID: project.id, path: path, pixels: pixels))
        }
        guard case .projectIconImage(let original) = await handler(f).handle(image(nil, nil)) else { Issue.record("expected image"); return }
        #expect(original.data == noise)
        guard case .projectIconImage(let tile) = await handler(f).handle(image(nil, 128), connection: UUID(), isRemote: true) else {
            Issue.record("expected image"); return
        }
        #expect(tile.type == "png" && tile.token == original.token)
        #expect(IconFixture.size(of: tile.data).map { [$0.width, $0.height] } == [128, 128])
        guard case .projectIconImage(let preview) = await handler(f).handle(image("logo.png", 192)) else { Issue.record("expected image"); return }
        #expect(IconFixture.size(of: preview.data)?.width == 256)
        guard case .projectIconImage(let bundle) = await handler(f).handle(image("App.icon", 64)) else { Issue.record("expected image"); return }
        #expect(IconFixture.size(of: bundle.data)?.width == 64)
        #expect(bundle.token.hasPrefix("App.icon:"))
        let folder = IconThumbnailCache(root: f.paths.iconCacheRoot).directory(for: project.id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
        _ = try await f.manager.removeProject(project.id, removeWorktrees: false, force: true)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func importFromABundleRendersAndKeepsTheProtections() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try writeBundle("App.icon", in: f.repo)
        let project = try await f.manager.addProject(path: f.repo.path)
        func importing(_ path: String) -> Request {
            .projectImportIcon(ImportProjectIconParams(projectID: project.id, data: Data(), ext: "png", sourcePath: path))
        }
        guard case .projectIconImported(let first) = await handler(f).handle(importing("App.icon"), connection: UUID(), isRemote: true) else {
            Issue.record("expected imported"); return
        }
        #expect(first.path == ".percolator/icon.png")
        let written = try Data(contentsOf: f.repo.appending(path: first.path))
        #expect(IconFixture.size(of: written)?.width == 1024)
        #expect(await f.store.project(project.id)?.settings?[.icon].user == nil)
        // Picked as the User icon: excluded like any personal import.
        _ = try await f.update(project, .icon, user: .set(.icon(.image(first.path))))
        #expect(exclude(f).contains(GitExclude.iconEntry))

        // A tracked icon is kept: the render goes beside it.
        try await GitFixture.git(["add", "-f", first.path], in: f.repo)
        try await GitFixture.git(["commit", "-m", "icon"], in: f.repo)
        guard case .projectIconImported(let second) = await handler(f).handle(importing("App.icon")) else { Issue.record("expected imported"); return }
        #expect(second.path == ".percolator/icon.local.png")
        #expect(try Data(contentsOf: f.repo.appending(path: first.path)) == written)

        try writeBundle("Bad.icon", in: f.repo, json: "{")
        try IconImageStoreTests.png.write(to: f.repo.appending(path: "logo.png"))
        for path in ["Bad.icon", "gone.icon", "logo.png", "../App.icon", "/tmp/App.icon"] {
            #expect(await failureCode(f, importing(path)) == .invalidRequest, "\(path)")
        }
    }

    @Test func aNonGitProjectSkipsTheExclude() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try IconImageStore().importImage(root: folder, data: IconImageStoreTests.png, ext: "png")
        let project = try await f.manager.addProject(path: folder.path)
        let updated = try await f.update(project, .icon, user: .set(.icon(.image(".percolator/icon.png"))))
        #expect(updated.settings?[.icon].user == .icon(.image(".percolator/icon.png")))
    }
}
