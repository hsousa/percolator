import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore
@_spi(Testing) import PercolatorStore

/// Startup migration (#248): an older daemon's `Project.tint`/`agentDefaults` move to the User layer
/// (`.percolator.local.json`, or `Project.userSettings` outside git or when the file can't be written).
@Suite(.timeLimit(.minutes(2))) struct SettingsMigrationTests {
    /// A daemon home with one project, written the way an older daemon left it.
    struct Legacy {
        let temp: TempDir
        let paths: PercolatorPaths
        let folder: URL
        let projectID: ProjectID

        var localFile: URL { folder.appending(path: ConfigLoader.localFileName) }
        var sharedFile: URL { folder.appending(path: ConfigLoader.repositoryFileName) }

        static func make(
            git: Bool = true, tint: String? = nil, agentDefaults: AgentSettings? = nil, userSettings: ProjectUserSettings? = nil
        ) async throws -> Legacy {
            let temp = try TempDir()
            let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
            try paths.createRoot()
            try paths.createDirectories()
            let folder: URL
            if git {
                folder = try await GitFixture.makeRepository(in: temp.url, name: "snout")
            } else {
                folder = temp.url.appending(path: "plain", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            let host = try HostIdentity.loadOrCreate(paths: paths)
            let store = StateStore(paths: paths, hub: EventHub())
            let project = try await store.addProject(at: folder.path) {
                Project(
                    id: ProjectID(host: host), name: folder.lastPathComponent, path: folder.path, isGitRepository: git,
                    tint: tint, agentDefaults: agentDefaults, userSettings: userSettings
                )
            }
            let legacy = Legacy(temp: temp, paths: paths, folder: folder, projectID: project.id)
            // Write the legacy keys by hand, the way an older daemon did (independent of `Project.encode`).
            var object = try #require(try JSONSerialization.jsonObject(with: Data(legacy.projectJSON().utf8)) as? [String: Any])
            if let tint { object["tint"] = tint }
            if let agentDefaults {
                object["agentDefaults"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(agentDefaults))
            }
            let json = try #require(String(data: try JSONSerialization.data(withJSONObject: object), encoding: .utf8))
            try StateRows.seedRaw(paths, project: (id: project.id.description, json: json))
            return legacy
        }

        /// Starts a daemon on the home (the real startup path), answers the stored project, and stops it.
        func start(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Project {
            let daemon = try await Daemon(paths: paths, version: "test", environment: StubClaude.environment)
            try await daemon.start()
            let project = await daemon.manager.store.project(projectID)
            // Once on CI the project was gone after a start (#1234): say what the store held.
            let held = await daemon.manager.store.snapshot.projects.map { "\($0.id) \($0.path)" }
            await daemon.stop()
            return try #require(project, "\(projectID) missing after start; store holds \(held)", sourceLocation: sourceLocation)
        }

        func local() throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: localFile)) as? [String: Any])
        }

        func localValue(_ section: String, _ key: String) throws -> String? {
            (try local()[section] as? [String: Any])?[key] as? String
        }

        /// The project's stored payload text.
        func projectJSON() throws -> String {
            let database = try DaemonDatabase.open(at: paths.databaseFile)
            defer { try? database.close() }
            let row = try #require(try database.read { try $0.projects() }.first { $0.id == projectID.description })
            return String(decoding: row.json, as: UTF8.self)
        }
    }

    static let defaults = AgentSettings(model: "sonnet", effort: "high", permissionMode: "plan")

    @Test(.timeLimit(.minutes(1)))
    func aGitProjectsLegacyValuesMoveIntoTheLocalFile() async throws {
        let l = try await Legacy.make(tint: "#abcdef", agentDefaults: Self.defaults)
        defer { l.temp.remove() }
        let project = try await l.start()
        #expect(try l.localValue("appearance", "tint") == "#ABCDEF")
        #expect(try l.localValue("agent", "model") == "sonnet")
        #expect(try l.localValue("agent", "effort") == "high")
        #expect(try l.localValue("agent", "permissionMode") == "plan")
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        #expect(project.userSettings == nil)
        #expect(project.settings?[.tint].user == .string("#ABCDEF"))
        #expect(project.settings?[.permissionMode].effective == .string("plan"))
        #expect(!FileManager.default.fileExists(atPath: l.sharedFile.path))
        let json = try l.projectJSON()
        #expect(!json.contains("agentDefaults"))
        #expect(!json.contains("\"tint\""))
        let exclude = try String(contentsOf: l.folder.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(GitExclude.contains(entryIn: exclude))
    }

    @Test(.timeLimit(.minutes(1)))
    func anUnrelatedProjectSaveKeepsTheLegacyValuesOnDiskUntilMigrated() async throws {
        let l = try await Legacy.make(tint: "#abcdef", agentDefaults: Self.defaults)
        defer { l.temp.remove() }
        let store = StateStore(paths: l.paths, hub: EventHub())
        _ = try await store.load()
        _ = try await store.updateProject(l.projectID) { $0.name = "renamed" }
        let reloaded = StateStore(paths: l.paths, hub: EventHub())
        _ = try await reloaded.load()
        let project = try #require(await reloaded.project(l.projectID))
        #expect(project.name == "renamed")
        #expect(project.tint == "#abcdef")
        #expect(project.agentDefaults == Self.defaults)
        let json = try l.projectJSON()
        #expect(json.contains("\"tint\""))
        #expect(json.contains("agentDefaults"))
        // Wire encoding (no userInfo flag) still omits them.
        let wire = try String(decoding: JSONEncoder().encode(project), as: UTF8.self)
        #expect(!wire.contains("\"tint\""))
        #expect(!wire.contains("agentDefaults"))
        _ = try await l.start()
        let migrated = try l.projectJSON()
        #expect(!migrated.contains("\"tint\""))
        #expect(!migrated.contains("agentDefaults"))
        #expect(try l.localValue("appearance", "tint") == "#ABCDEF")
    }

    @Test(.timeLimit(.minutes(1)))
    func aKeyTheLocalFileAlreadySetsIsKeptAndTheLegacyValueDropped() async throws {
        let l = try await Legacy.make(tint: "#222222", agentDefaults: AgentSettings(model: "opus"))
        defer { l.temp.remove() }
        try GitFixture.write(##"{"appearance": {"tint": "#111111"}}"##, to: ConfigLoader.localFileName, in: l.folder)
        let project = try await l.start()
        #expect(try l.localValue("appearance", "tint") == "#111111")
        #expect(try l.localValue("agent", "model") == "opus")
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        #expect(project.userSettings == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func anInvalidLegacyTintIsDropped() async throws {
        let l = try await Legacy.make(tint: "crimson", agentDefaults: AgentSettings(model: "opus"))
        defer { l.temp.remove() }
        let project = try await l.start()
        #expect(try l.local()["appearance"] == nil)
        #expect(try l.localValue("agent", "model") == "opus")
        #expect(project.tint == nil)
        #expect(project.userSettings == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aNonGitProjectsLegacyValuesMoveIntoUserSettings() async throws {
        let l = try await Legacy.make(git: false, tint: "#00ff00", agentDefaults: Self.defaults)
        defer { l.temp.remove() }
        let project = try await l.start()
        #expect(project.userSettings == ProjectUserSettings(tint: "#00FF00", model: "sonnet", effort: "high", permissionMode: "plan"))
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        #expect(project.settings?[.model].effective == .string("sonnet"))
        #expect(!FileManager.default.fileExists(atPath: l.localFile.path))
        #expect(!FileManager.default.fileExists(atPath: l.sharedFile.path))
    }

    @Test(.timeLimit(.minutes(2)))
    func aReadOnlyFolderFallsBackToUserSettingsAndALaterStartMovesThemIntoTheFile() async throws {
        let l = try await Legacy.make(
            tint: "#123456", agentDefaults: Self.defaults, userSettings: ProjectUserSettings(effort: "low")
        )
        defer { l.temp.remove() }
        #expect(chmod(l.folder.path, 0o555) == 0)
        defer { chmod(l.folder.path, 0o755) }
        let fallback = try await l.start()
        // A key already in `userSettings` keeps its value.
        #expect(fallback.userSettings == ProjectUserSettings(tint: "#123456", model: "sonnet", effort: "low", permissionMode: "plan"))
        #expect(fallback.tint == nil)
        #expect(fallback.agentDefaults == nil)
        #expect(fallback.settings?[.tint].effective == .string("#123456"))
        #expect(fallback.settings?[.model].user == .string("sonnet"))
        #expect(!FileManager.default.fileExists(atPath: l.localFile.path))

        #expect(chmod(l.folder.path, 0o755) == 0)
        let moved = try await l.start()
        #expect(moved.userSettings == nil)
        #expect(try l.localValue("appearance", "tint") == "#123456")
        #expect(try l.localValue("agent", "model") == "sonnet")
        #expect(try l.localValue("agent", "effort") == "low")
        #expect(try l.localValue("agent", "permissionMode") == "plan")
        #expect(moved.settings?[.effort].user == .string("low"))
        #expect(!FileManager.default.fileExists(atPath: l.sharedFile.path))
    }

    @Test(.timeLimit(.minutes(1)))
    func anInvalidLocalFileFallsBackToUserSettingsAndIsLeftAlone() async throws {
        let l = try await Legacy.make(tint: "#123456", agentDefaults: AgentSettings(model: "opus"))
        defer { l.temp.remove() }
        let broken = "{ not json"
        try GitFixture.write(broken, to: ConfigLoader.localFileName, in: l.folder)
        let project = try await l.start()
        #expect(project.userSettings == ProjectUserSettings(tint: "#123456", model: "opus"))
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        #expect(try String(contentsOf: l.localFile, encoding: .utf8) == broken)
    }

    @Test(.timeLimit(.minutes(1)))
    func aMissingFolderFallsBackToUserSettings() async throws {
        let l = try await Legacy.make(tint: "#123456", agentDefaults: AgentSettings(effort: "max"))
        defer { l.temp.remove() }
        try FileManager.default.removeItem(at: l.folder)
        let project = try await l.start()
        #expect(project.userSettings == ProjectUserSettings(tint: "#123456", effort: "max"))
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        #expect(!FileManager.default.fileExists(atPath: l.folder.path))
    }

    @Test(.timeLimit(.minutes(2)))
    func aSecondStartChangesNothing() async throws {
        let l = try await Legacy.make(tint: "#123456", agentDefaults: Self.defaults)
        defer { l.temp.remove() }
        _ = try await l.start()
        let file = try Data(contentsOf: l.localFile)
        let json = try l.projectJSON()
        _ = try await l.start()
        #expect(try Data(contentsOf: l.localFile) == file)
        #expect(try l.projectJSON() == json)
    }

    @Test(.timeLimit(.minutes(1)))
    func legacyValuesBesideUserSettingsFillOnlyTheKeysNothingSets() async throws {
        // An older daemon wrote legacy values to a project that had already been migrated to the fallback.
        let l = try await Legacy.make(
            tint: "#333333", agentDefaults: AgentSettings(model: "sonnet", effort: "high"),
            userSettings: ProjectUserSettings(model: "opus", permissionMode: "acceptEdits")
        )
        defer { l.temp.remove() }
        try GitFixture.write(##"{"agent": {"effort": "low"}}"##, to: ConfigLoader.localFileName, in: l.folder)
        let project = try await l.start()
        #expect(try l.localValue("appearance", "tint") == "#333333")
        #expect(try l.localValue("agent", "model") == "opus")
        #expect(try l.localValue("agent", "effort") == "low")
        #expect(try l.localValue("agent", "permissionMode") == "acceptEdits")
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        #expect(project.userSettings == nil)
    }

    @Test(.timeLimit(.minutes(1)))
    func aTrackedLocalFileGetsNoPermissionModeWhichStaysInUserSettings() async throws {
        let l = try await Legacy.make(tint: "#123456", agentDefaults: AgentSettings(model: "opus", permissionMode: "plan"))
        defer { l.temp.remove() }
        try GitFixture.write(#"{"agent": {"effort": "low"}}"#, to: ConfigLoader.localFileName, in: l.folder)
        try await GitFixture.commitAll("track the local file", in: l.folder)
        let project = try await l.start()
        #expect(try l.localValue("agent", "model") == "opus")
        #expect(try l.localValue("appearance", "tint") == "#123456")
        #expect(try l.localValue("agent", "permissionMode") == nil)
        #expect(project.userSettings == ProjectUserSettings(permissionMode: "plan"))
        #expect(project.tint == nil)
        #expect(project.agentDefaults == nil)
        // The fallback's value applies (it isn't gated).
        #expect(project.settings?[.permissionMode].effective == .string("plan"))
    }

    @Test func theMigrationPublishesOneUpsertPerProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(project.id) {
            $0.tint = "#123456"
            $0.agentDefaults = AgentSettings(model: "opus")
        }
        var events = f.hub.subscribe().makeAsyncIterator()
        await f.manager.migrateLegacySettings()
        await f.manager.refreshAllSettings()
        try await f.store.updateProject(project.id) { $0.name = "marker" }
        var upserts: [Project] = []
        while let event = await events.next() {
            guard case .projectUpserted(let upserted) = event.event, upserted.id == project.id else { continue }
            if upserted.name == "marker" { break }
            upserts.append(upserted)
        }
        #expect(upserts.count == 1)
        #expect(upserts.first?.tint == nil)
        #expect(upserts.first?.agentDefaults == nil)
        #expect(upserts.first?.settings?[.tint].user == .string("#123456"))
        #expect(upserts.first?.settings?[.model].user == .string("opus"))
    }
}

extension SettingsMigrationTests {
    struct InjectedFailure: Error {}

    @Test func aThrowAfterSomeKeysWereWrittenLeavesOnlyTheUnwrittenOnesInUserSettings() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try await f.store.updateProject(project.id) {
            $0.tint = "#123456"
            $0.agentDefaults = AgentSettings(model: "opus", effort: "high")
        }
        // Keys go in `ProjectSettingKey` order: tint is written, then the write of `model` fails.
        await f.manager.setBeforeLocalWriteForTesting { key in
            if key == .model { throw InjectedFailure() }
        }
        await f.manager.migrateLegacySettings()
        let stored = try #require(await f.store.project(project.id))
        let local = f.repo.appending(path: ConfigLoader.localFileName)
        let json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: local)) as? [String: Any])
        #expect((json["appearance"] as? [String: Any])?["tint"] as? String == "#123456")
        #expect(json["agent"] == nil)
        #expect(stored.userSettings == ProjectUserSettings(model: "opus", effort: "high"))
        #expect(stored.tint == nil)
        #expect(stored.agentDefaults == nil)
    }

    @Test func aFallbackHoldingOnlyAGatedKeyBesideATrackedLocalFileIsNotRetried() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let project = try await f.manager.addProject(path: f.repo.path)
        try GitFixture.write(#"{"agent": {"effort": "low"}}"#, to: ConfigLoader.localFileName, in: f.repo)
        try await GitFixture.commitAll("track the local file", in: f.repo)
        try await f.store.updateProject(project.id) { $0.userSettings = ProjectUserSettings(permissionMode: "plan") }
        let before = await f.manager.projectSettings.resolveCount
        await f.manager.migrateLegacySettings()
        #expect(await f.manager.projectSettings.resolveCount == before)
        #expect(await f.store.project(project.id)?.userSettings == ProjectUserSettings(permissionMode: "plan"))

        // A fallback with a movable key is still retried.
        try await f.store.updateProject(project.id) { $0.userSettings = ProjectUserSettings(effort: "max", permissionMode: "plan") }
        await f.manager.migrateLegacySettings()
        #expect(await f.manager.projectSettings.resolveCount > before)
    }
}
