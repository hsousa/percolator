import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.updateSetting` with icons, and `ProjectSettings.resolvedIcon` (#133).
@Suite(.timeLimit(.minutes(1))) struct ProjectIconSettingsTests {
    func token(_ f: ManagerFixture, _ project: Project) async -> String? {
        guard case .image(_, let token)? = await f.store.project(project.id)?.settings?.resolvedIcon else { return nil }
        return token
    }

    /// A changed image file gives a new token at the next refresh (here the start-up `refreshAllSettings`).
    @Test func aChangedImageGetsANewTokenOnRefreshAll() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let logo = f.repo.appending(path: "logo.png")
        try Data(repeating: 0x41, count: 9).write(to: logo)
        let project = try await f.manager.addProject(path: f.repo.path)
        _ = try await f.update(project, .icon, user: .set(.icon(.image("logo.png"))))
        let before = try #require(await token(f, project))
        try Data(repeating: 0x42, count: 10).write(to: logo)
        await f.manager.refreshAllSettings()
        let after = try #require(await token(f, project))
        #expect(after != before)
        #expect(after.hasSuffix(":10"))
        #expect(await f.manager.projectSettings.iconPaths.path(for: project.id) == logo.canonicalized.path)
    }

    @Test func resolvedIconFollowsTheEffectiveLayer() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .icon, user: .set(.icon(.symbol("star"))))
        #expect(updated.settings?.resolvedIcon == .symbol("star"))
    }

    /// #1583: written to the config file, resolved, and refused when it isn't one emoji.
    @Test func anEmojiIconIsWrittenResolvedAndChecked() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        let updated = try await f.update(project, .icon, shared: .set(.icon(.emoji("👩🏽‍💻"))))
        #expect(updated.settings?.resolvedIcon == .emoji("👩🏽‍💻"))
        let data = try Data(contentsOf: f.repo.appending(path: ".percolator.json"))
        #expect(try JSONDecoder().decode(PercolatorConfig.self, from: data).appearance?.icon == .emoji("👩🏽‍💻"))
        let error = await #expect(throws: ProtocolError.self) { try await f.update(project, .icon, user: .set(.icon(.emoji("🚀🏡")))) }
        #expect(error?.code == .invalidRequest)
        #expect(await f.store.projects.first?.settings?.resolvedIcon == .emoji("👩🏽‍💻"))
    }

    @Test func sharedImageResolvesAndUserOverrides() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        try Data(repeating: 0x41, count: 4).write(to: f.repo.appending(path: "logo.png"))
        let project = try await f.manager.addProject(path: f.repo.path)
        var updated = try await f.update(project, .icon, shared: .set(.icon(.image("logo.png"))))
        guard case .image(let path, _)? = updated.settings?.resolvedIcon else {
            Issue.record("expected a resolved image")
            return
        }
        #expect(path == "logo.png")
        updated = try await f.update(project, .icon, user: .set(.icon(.symbol("bolt"))))
        #expect(updated.settings?.resolvedIcon == .symbol("bolt"))
    }
}
