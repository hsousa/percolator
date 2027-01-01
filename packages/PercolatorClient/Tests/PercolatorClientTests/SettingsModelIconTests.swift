import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorClient

@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsModelIconTests {
    private func connected(_ project: Project, _ handler: @escaping @Sendable (Request) -> Response) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project]), responder: handler)
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return (store, link)
    }

    private func tempFile(_ name: String, bytes: Int) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        try Data(count: bytes).write(to: url)
        return url
    }

    private static func isUpdate(_ request: Request) -> Bool { if case .projectUpdateSetting = request { true } else { false } }

    /// #1583: Reset to Default clears the colour and the icon in every layer that sets them, and asks nothing for the rest.
    @Test(.timeLimit(.minutes(1)))
    func resetClearsOnlyWhatIsSet() async throws {
        var project = Fixtures.project()
        project.settings = ProjectSettings(
            entries: [.icon: ProjectSettingEntry(user: .icon(.emoji("🚀"))), .tint: ProjectSettingEntry(inherited: .string("#B3122E"))], sharedAvailable: true)
        let shown = project
        let (store, link) = await connected(project) { _ in .project(shown) }
        #expect(store.supportsEmojiIcons)
        try await store.resetAppearance(of: project.id)
        let writes = link.intents.compactMap { if case .projectUpdateSetting(let params) = $0 { params } else { nil } }
        #expect(writes.map(\.key) == [.icon])
        #expect(writes.first?.user == .remove && writes.first?.shared == .remove)
        await store.stop()
        #expect(!store.supportsEmojiIcons, "not connected: nothing is known of its daemon")
    }

    /// #1583: the iPhone shows no scopes, so its reset never touches what the repo shares.
    @Test(.timeLimit(.minutes(1)))
    func resetOfOwnValuesLeavesSharedOnesAlone() async throws {
        var project = Fixtures.project()
        project.settings = ProjectSettings(entries: [
            .icon: ProjectSettingEntry(user: .icon(.emoji("🚀")), shared: .icon(.symbol("star"))),
            .tint: ProjectSettingEntry(shared: .string("#B3122E")),
        ], sharedAvailable: true)
        let shown = project
        let (store, link) = await connected(project) { _ in .project(shown) }
        try await store.resetAppearance(of: project.id, ownOnly: true)
        let writes = link.intents.compactMap { if case .projectUpdateSetting(let params) = $0 { params } else { nil } }
        #expect(writes.map(\.key) == [.icon])
        #expect(writes.first?.user == .remove && writes.first?.shared == nil)
        await store.stop()
    }

    /// #1583: a colour is the person's own; Default takes it away again.
    @Test(.timeLimit(.minutes(1)))
    func setTintWritesThePersonsColorAndDefaultRemovesIt() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .project(Fixtures.project()) }
        try await store.setTint("#1C7ED6", project: project)
        try await store.setTint(nil, project: project)
        let writes = link.intents.compactMap { if case .projectUpdateSetting(let params) = $0 { params } else { nil } }
        #expect(writes.map(\.key) == [.tint, .tint])
        #expect(writes.map(\.user) == [.set(.string("#1C7ED6")), .remove])
        #expect(writes.allSatisfy { $0.shared == nil })
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anOversizeFileFailsBeforeAnyRequest() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .accepted }
        let url = try tempFile("big.png", bytes: SettingsModel.maxIconImageBytes + 1)
        await #expect(throws: SettingsModel.IconImportError.tooLarge) {
            try await store.importIconImage(fileURL: url, project: project.id, scope: .useUser)
        }
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingFileFailsBeforeAnyRequest() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .accepted }
        let url = FileManager.default.temporaryDirectory.appending(path: "missing-\(UUID().uuidString).png")
        await #expect(throws: (any Error).self) {
            try await store.importIconImage(fileURL: url, project: project.id, scope: .useUser)
        }
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    /// #651: the stat and the read run off the main actor (`@concurrent`), with the same checks.
    @Test(.timeLimit(.minutes(1)))
    func theIconFileIsReadWithTheSameChecks() async throws {
        let url = try tempFile("ok.PNG", bytes: 10)
        #expect(try await DaemonStore.readIconFile(url) == ("png", Data(count: 10)))
        let big = try tempFile("big.png", bytes: SettingsModel.maxIconImageBytes + 1)
        await #expect(throws: SettingsModel.IconImportError.tooLarge) { _ = try await DaemonStore.readIconFile(big) }
        let gif = try tempFile("anim.gif", bytes: 10)
        await #expect(throws: SettingsModel.IconImportError.unsupportedType) { _ = try await DaemonStore.readIconFile(gif) }
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnsupportedTypeFailsBeforeAnyRequest() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .accepted }
        let url = try tempFile("anim.gif", bytes: 10)
        await #expect(throws: SettingsModel.IconImportError.unsupportedType) {
            try await store.importIconImage(fileURL: url, project: project.id, scope: .useUser)
        }
        #expect(link.intents.isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func importThenUpdatesTheSettingWithTheReturnedPath() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { request in
            switch request {
            case .projectImportIcon: .projectIconImported(ImportProjectIconResult(path: ".percolator/icon.png"))
            case .projectUpdateSetting: .project(Fixtures.project())
            default: .failure(ProtocolError(code: .invalidRequest, message: "unexpected"))
            }
        }
        let url = try tempFile("Logo.PNG", bytes: 10)
        try await store.importIconImage(fileURL: url, project: project.id, scope: .useShared)
        let intents = link.intents
        #expect(intents.count == 2)
        guard case .projectImportIcon(let params)? = intents.first else { Issue.record("no import first"); return }
        #expect(params.ext == "png")
        #expect(params.data.count == 10)
        guard case .projectUpdateSetting(let update)? = intents.last else { Issue.record("no update"); return }
        #expect(update.key == .icon)
        #expect(update.shared == .set(.icon(.image(".percolator/icon.png"))))
        #expect(update.user == .remove)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anImportFailureSendsNoUpdate() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .failure(ProtocolError(code: .invalidRequest, message: "no")) }
        let url = try tempFile("a.svg", bytes: 10)
        await #expect(throws: ProtocolError.self) { try await store.importIconImage(fileURL: url, project: project.id, scope: .useUser) }
        #expect(link.intents.filter(Self.isUpdate).isEmpty)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func anUpdateFailureSurfacesAndTheImportedFileStays() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { request in
            switch request {
            case .projectImportIcon: .projectIconImported(ImportProjectIconResult(path: ".percolator/icon.png"))
            default: .failure(ProtocolError(code: .invalidRequest, message: "refused"))
            }
        }
        let url = try tempFile("a.png", bytes: 10)
        await #expect(throws: ProtocolError.self) { try await store.importIconImage(fileURL: url, project: project.id, scope: .useUser) }
        #expect(link.intents.count == 2)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func candidatesAreAskedForTheProject() async throws {
        let project = Fixtures.project()
        let found = [IconCandidate(path: "resources/logo.png", kind: .file, token: "t")]
        let (store, link) = await connected(project) { _ in .projectIconCandidates(ProjectIconCandidates(candidates: found)) }
        #expect(try await store.projectIconCandidates(project.id) == found)
        guard case .projectIconCandidates(let params)? = link.intents.last else { Issue.record("no request"); return }
        #expect(params.projectID == project.id)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aCandidateImageIsAskedByPath() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .projectIconImage(ProjectIconImage(data: Data([1]), type: "png", token: "t")) }
        #expect(try await store.projectIconImage(project.id, path: "a.icon").data == Data([1]))
        guard case .projectIconImage(let params)? = link.intents.last else { Issue.record("no request"); return }
        #expect(params.path == "a.icon")
        _ = try await store.projectIconImage(project.id)
        guard case .projectIconImage(let resolved)? = link.intents.last else { Issue.record("no request"); return }
        #expect(resolved.path == nil)
        #expect(resolved.pixels == nil)
        _ = try await store.projectIconImage(project.id, path: "a.png", pixels: 256)
        guard case .projectIconImage(let sized)? = link.intents.last else { Issue.record("no request"); return }
        #expect(sized.path == "a.png" && sized.pixels == 256)
        await store.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aBundleImportSendsTheSourcePathAndNoBytes() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .projectIconImported(ImportProjectIconResult(path: ".percolator/icon.png")) }
        #expect(try await store.importProjectIcon(project.id, sourcePath: "resources/App.icon") == ".percolator/icon.png")
        guard case .projectImportIcon(let params)? = link.intents.last else { Issue.record("no request"); return }
        #expect(params.sourcePath == "resources/App.icon")
        #expect(params.data.isEmpty)
        await store.stop()
    }

    @Test func iconDisplayHasSymbolImageAndNoneOnly() {
        let image = ProjectSettings(entries: [.icon: ProjectSettingEntry(user: .icon(.image("res/logo.png")))])
        #expect(SettingsModel.iconDisplay(image) == .image("logo.png"))
        #expect(SettingsModel.iconDisplay(nil) == .none)
    }

    /// #902: an image resolved with none set in the repo's layers is the one the daemon found; it covers a global icon.
    @Test func iconDisplayShowsTheDetectedImage() {
        let detected = ResolvedProjectIcon.image(path: "public/favicon.png", token: "t")
        #expect(SettingsModel.iconDisplay(ProjectSettings(resolvedIcon: detected)) == .image("favicon.png"))
        let overGlobal = ProjectSettings(entries: [.icon: ProjectSettingEntry(inherited: .icon(.symbol("star")))], resolvedIcon: detected)
        #expect(SettingsModel.iconDisplay(overGlobal) == .image("favicon.png"))
        let own = ProjectSettings(entries: [.icon: ProjectSettingEntry(user: .icon(.symbol("hammer")))], resolvedIcon: .symbol("hammer"))
        #expect(SettingsModel.iconDisplay(own) == .symbol("hammer"))
    }

    @Test(.timeLimit(.minutes(1)))
    func setIconWritesTheChosenScope() async throws {
        let project = Fixtures.project()
        let (store, link) = await connected(project) { _ in .project(Fixtures.project()) }
        try await store.setIcon(.symbol("star"), project: project.id, scope: .useUser)
        guard case .projectUpdateSetting(let update)? = link.intents.last else { Issue.record("no update"); return }
        #expect(update.user == .set(.icon(.symbol("star"))))
        #expect(update.shared == nil)
        await store.stop()
    }
}
