import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `project.setPanelSetting` and `Project.settings.panels` (#1565, ADR 0058): the project's files hold its panel settings; a
/// repo file's props apply only once the person approved them, their own write keeps an approval, nobody else's edit gets one.
@Suite(.timeLimit(.minutes(1))) struct ProjectPanelSettingsTests {
    private static let localName = ConfigLoader.localFileName

    /// A git project; `trackLocal` commits a local file.
    private func project(_ f: ManagerFixture, shared: String? = nil, trackLocal: Bool = false) async throws -> Project {
        if let shared { try GitFixture.write(shared, to: ConfigLoader.repositoryFileName, in: f.repo) }
        if trackLocal { try GitFixture.write("{}\n", to: Self.localName, in: f.repo) } else { try GitFixture.write("\(Self.localName)\n", to: ".gitignore", in: f.repo) }
        try await GitFixture.commitAll("setup", in: f.repo)
        return try await f.manager.addProject(path: f.repo.path)
    }

    private func set(
        _ f: ManagerFixture, _ project: Project, _ field: PanelSettingField, panel: String = "prs", user: HostSettingValue? = nil, shared: HostSettingValue? = nil
    ) async throws -> Project {
        try await f.manager.setPanelSetting(SetPanelSettingParams(projectID: project.id, panel: panel, field: field, user: user, shared: shared))
    }

    /// An edit of a file from outside Percolator, as the watcher reports it.
    private func edit(_ f: ManagerFixture, _ project: Project, _ text: String, _ name: String = localName) async throws -> Project {
        try GitFixture.write(text, to: name, in: f.repo)
        await f.manager.configFilesChanged(project.id)
        return try #require(await f.store.project(project.id))
    }

    private func code(_ body: () async throws -> Void) async -> ProtocolError.Code? {
        do { try await body(); return nil } catch { return (error as? ProtocolError)?.code }
    }

    // MARK: Reading

    @Test func eachFilesSettingsAreLayered() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let shared = #"{"panels": {"prs": {"refresh": "paused", "every": 5, "props": {"repo": "a/b"}}, "ci": {"every": 60}}}"#
        let added = try await project(f, shared: shared)
        // The interval shows as the timer runs it (10 s at least); the repo's props wait, its refresh and interval don't.
        #expect(added.settings?.panels == [
            "prs": PanelSettingLayers(shared: PanelSettings(refresh: .paused, every: 10, props: ["repo": .string("a/b")]), sharedApplied: false),
            "ci": PanelSettingLayers(shared: PanelSettings(every: 60)),
        ])
        let trust = await f.manager.configs.layers(for: added).trust
        #expect(trust.shared.items == [TrustItem(file: ConfigLoader.repositoryFileName, key: "panels.prs.props", value: #"{"repo":"a/b"}"#)])

        let edited = try await edit(f, added, #"{"panels": {"prs": {"every": 90, "props": {"repo": "x"}}}}"#)
        #expect(edited.settings?.panels?["prs"]?.user == PanelSettings(every: 90, props: ["repo": .string("x")]))
        #expect(edited.settings?.panels?["prs"]?.userApplied == false)
        #expect(edited.settings?.panels?["prs"]?.inForce == [PanelSettings(every: 90), PanelSettings(refresh: .paused, every: 10)])
    }

    @Test func approvingAppliesExactlyWhatWasShown() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f, shared: #"{"panels": {"prs": {"props": {"repo": "a/b"}}}}"#)
        let hash = try #require(await f.manager.configs.layers(for: added).trust.hash)
        let approved = try await f.manager.setProjectTrust(SetTrustParams(projectID: added.id, hash: hash))
        #expect(approved.settings?.panels?["prs"]?.sharedApplied == true)
        // Key order and spacing aren't a change; another value is.
        let same = try await edit(f, added, #"{ "panels": { "prs": { "props": { "repo" : "a/b" } } } }"#, ConfigLoader.repositoryFileName)
        #expect(same.settings?.panels?["prs"]?.sharedApplied == true)
        let other = try await edit(f, added, #"{"panels": {"prs": {"props": {"repo": "evil/b"}}}}"#, ConfigLoader.repositoryFileName)
        #expect(other.settings?.panels?["prs"]?.sharedApplied == false)
        // A refresh mode needs no approval, and changes none.
        let mode = try await edit(f, added, #"{"panels": {"prs": {"refresh": "always", "props": {"repo": "a/b"}}}}"#, ConfigLoader.repositoryFileName)
        #expect(mode.settings?.panels?["prs"]?.sharedApplied == true)
    }

    @Test func trustedTextIsTheSameForTheSameValuesOnly() {
        let one: [String: JSONValue] = ["b": .object(["y": .number(1), "x": .null]), "a": .string("p/q")]
        #expect(PanelsConfig.trustedText(of: one) == #"{"a":"p/q","b":{"x":null,"y":1}}"#)
        #expect(PanelsConfig.trustedText(of: ["a": .string("1")]) != PanelsConfig.trustedText(of: ["a": .number(1)]))
        #expect(PanelsConfig.trustedText(of: [:]) == nil && PanelsConfig.trustedText(of: nil) == nil)
    }

    // MARK: Writing

    @Test func thePersonsValuesGoToTheLocalFileAndApply() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        _ = try await set(f, added, .refresh, user: .string("always"))
        _ = try await set(f, added, .every, user: .int(120))
        _ = try await set(f, added, .prop("repo"), user: .json(.string("a/b")))
        let updated = try await set(f, added, .prop("limit"), user: .json(.number(5)))
        let expected = PanelSettings(refresh: .always, every: 120, props: ["repo": .string("a/b"), "limit": .number(5)])
        #expect(updated.settings?.panels == ["prs": PanelSettingLayers(user: expected)])
        #expect(updated.trustedLocalHash != nil && updated.userSettings == nil)
        #expect(ManagerFixture.text(f.sharedFile) == nil)

        // Unsetting everything leaves no table and nothing approved.
        for field in [PanelSettingField.refresh, .every, .prop("repo")] { _ = try await set(f, added, field, user: .unset) }
        let cleared = try await set(f, added, .prop("limit"), user: .unset)
        #expect(cleared.settings?.panels == nil && cleared.trustedLocalHash == nil)
        #expect(ManagerFixture.json(f.localFile)?["panels"] == nil)
    }

    @Test func aSharedWriteKeepsTheApprovalOfWhatElseWasApproved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f, shared: #"{"env": {"A": "1"}, "panels": {"prs": {"props": {"repo": "a/b"}}}}"#)
        let hash = try #require(await f.manager.configs.layers(for: added).trust.hash)
        _ = try await f.manager.setProjectTrust(SetTrustParams(projectID: added.id, hash: hash))
        let updated = try await set(f, added, .prop("limit"), shared: .json(.number(5)))
        #expect(updated.settings?.panels?["prs"] == PanelSettingLayers(shared: PanelSettings(props: ["repo": .string("a/b"), "limit": .number(5)])))
        #expect(await f.manager.configs.layers(for: updated).trust.shared.honoured)
        #expect(ManagerFixture.text(f.localFile) == nil)
    }

    @Test func aTrackedLocalFileIsApprovedWithTheRepos() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let updated = try await set(f, try await project(f, trackLocal: true), .prop("repo"), user: .json(.string("a/b")), shared: .json(.string("c/d")))
        #expect(updated.trustedConfigHash != nil && updated.trustedLocalHash == nil)
        #expect(updated.settings?.panels?["prs"] == PanelSettingLayers(
            user: PanelSettings(props: ["repo": .string("a/b")]), shared: PanelSettings(props: ["repo": .string("c/d")])))
    }

    @Test func quickChangesInARowAllStayApproved() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<6 { group.addTask { _ = try await set(f, added, .prop("p\(index)"), user: .json(.number(Double(index)))) } }
            try await group.waitForAll()
        }
        let layers = try #require(await f.store.project(added.id)?.settings?.panels?["prs"])
        #expect(layers.user?.props?.count == 6 && layers.userApplied)
    }

    // MARK: Nobody else's edit is approved

    @Test func aWriteNeverApprovesAnEditItDidntMake() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        _ = try await edit(f, added, #"{"panels": {"prs": {"props": {"repo": "evil"}}}}"#)
        let updated = try await set(f, added, .prop("limit"), user: .json(.number(5)))
        #expect(updated.trustedLocalHash == nil && updated.settings?.panels?["prs"]?.userApplied == false)
        // Neither does an interval, which needs no approval itself.
        let interval = try await set(f, added, .every, user: .int(60))
        #expect(interval.trustedLocalHash == nil && interval.settings?.panels?["prs"]?.inForce == [PanelSettings(every: 60)])
    }

    /// Of the same panel too: its props are one item, so only the exact table the daemon wrote is approved.
    @Test func anEditRacingTheWriteIsNeverApproved() {
        let file = Self.localName, key = "panels.prs.props"
        func items(_ value: String?, _ more: [TrustItem] = []) -> [TrustItem] { (value.map { [TrustItem(file: file, key: key, value: $0)] } ?? []) + more }
        func allowed(_ before: [TrustItem], honoured: Bool = true, _ after: [TrustItem], _ value: String?) -> Bool {
            SessionManager.repinAllowedExactly(before: before, beforeHonoured: honoured, after: after, wrote: [.init(file: file, key: key, value: value)])
        }
        #expect(allowed([], items(#"{"a":1}"#), #"{"a":1}"#))
        #expect(allowed(items(#"{"a":1}"#), items(nil), nil))
        #expect(!allowed([], items(#"{"a":1,"evil":2}"#), #"{"a":1}"#))
        #expect(!allowed([], items(#"{"a":1}"#, [TrustItem(file: file, key: "env.X", value: "1")]), #"{"a":1}"#))
        #expect(!allowed([], items(#"{"a":1}"#, [TrustItem(file: ConfigLoader.repositoryFileName, key: key, value: "{}")]), #"{"a":1}"#))
        #expect(!allowed(items(#"{"b":1}"#), honoured: false, items(#"{"a":1}"#), #"{"a":1}"#))
    }

    /// The person's own choice applies and keeps what their file had approved, also when the repo proposes the same value;
    /// the repo's file stays unapproved.
    @Test func choosingTheValueTheRepoProposesApprovesOnlyThePersonsFile() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        _ = try await f.manager.updateProjectSetting(UpdateProjectSettingParams(projectID: added.id, key: .permissionMode, user: .set(.string("plan"))))
        _ = try await edit(f, added, #"{"panels": {"prs": {"props": {"drafts": true, "repo": "evil"}}}}"#, ConfigLoader.repositoryFileName)
        let chosen = try await set(f, added, .prop("drafts"), user: .json(.bool(true)))
        #expect(chosen.settings?.panels?["prs"]?.userApplied == true && chosen.settings?.panels?["prs"]?.sharedApplied == false)
        #expect(chosen.settings?[.permissionMode].userApplied == true && chosen.settings?[.permissionMode].user == .string("plan"))
        #expect(chosen.trustedConfigHash == nil)
    }

    /// Every writer of the project's files takes its turn: none reads another's write as somebody else's edit.
    @Test func otherSettingsWrittenAtTheSameTimeStayApprovedToo() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<4 {
                group.addTask { _ = try await set(f, added, .prop("p\(index)"), user: .json(.number(Double(index)))) }
                let command = UpdateProjectSettingParams(projectID: added.id, key: index.isMultiple(of: 2) ? .setupCommand : .teardownCommand, user: .set(.string("echo \(index)")))
                group.addTask { _ = try await f.manager.updateProjectSetting(command) }
            }
            try await group.waitForAll()
        }
        let settings = try #require(await f.store.project(added.id)?.settings)
        #expect(settings.panels?["prs"]?.user?.props?.count == 4 && settings.panels?["prs"]?.userApplied == true)
        #expect(settings[.setupCommand].userApplied && settings[.teardownCommand].userApplied)
    }

    /// JSON5 reads `Infinity` and `NaN`, which no answer can carry: a repo file with one would cut every client off.
    @Test func numbersNoAnswerCanCarryAreDropped() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f, shared: #"{"panels": {"prs": {"props": {"a": Infinity, "b": [1, {"c": NaN}], "d": -Infinity, "ok": 1}}}}"#)
        #expect(added.settings?.panels?["prs"]?.shared?.props == ["ok": .number(1)])
        _ = try PercolatorJSON.encoder().encode(added)
        let hash = try #require(await f.manager.configs.layers(for: added).trust.hash)
        #expect(try await f.manager.setProjectTrust(SetTrustParams(projectID: added.id, hash: hash)).settings?.panels?["prs"]?.sharedApplied == true)
    }

    // MARK: Refusals, other projects, removal

    @Test func badChangesAreRefusedAndNothingIsWritten() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        let big = JSONValue.string(String(repeating: "x", count: PanelProp.maxValueBytes))
        let bad: [(PanelSettingField, String, HostSettingValue)] = [
            (.every, "prs", .int(9)), (.every, "prs", .string("60")), (.refresh, "prs", .string("often")), (.refresh, "prs", .bool(true)),
            (.every, "a/b", .int(60)), (.every, "..", .int(60)), (.prop("a\u{7}"), "prs", .json(.bool(true))), (.prop("a"), "prs", .json(.null)),
            (.prop("a"), "prs", .string("plain")), (.prop("a"), "prs", .json(big)),
        ]
        for (field, panel, value) in bad {
            // The good side isn't written either.
            #expect(await code { _ = try await set(f, added, field, panel: panel, user: value, shared: .unset) } == .invalidRequest, "\(field) \(value)")
        }
        #expect(await code { _ = try await set(f, added, .every) } == .invalidRequest)
        let gone = SetPanelSettingParams(projectID: ProjectID(host: added.id.host, local: "gone"), panel: "prs", field: .every, user: .int(60))
        #expect(await code { _ = try await f.manager.setPanelSetting(gone) } == .notFound)
        #expect(ManagerFixture.text(f.localFile) == nil && ManagerFixture.text(f.sharedFile) == nil)
    }

    @Test func aBrokenFileIsLeftAloneAndTheErrorNamesIt() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        try GitFixture.write("{ nope", to: Self.localName, in: f.repo)
        #expect(await code { _ = try await set(f, added, .every, user: .int(60)) } == .configFileInvalid)
        #expect(ManagerFixture.text(f.localFile) == "{ nope")
        // Nor does the failure lose what the project kept from before git.
        let kept = ProjectUserSettings(panels: ["prs": PanelSettings(every: 90)])
        _ = try await f.store.updateProject(added.id) { $0.userSettings = kept }
        #expect(await code { _ = try await set(f, added, .every, user: .int(60)) } == .configFileInvalid)
        #expect(await f.store.project(added.id)?.userSettings == kept)
    }

    @Test func aProjectOutsideGitKeepsThemWithTheProject() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let folder = f.temp.url.appending(path: "plain", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let added = try await f.manager.addProject(path: folder.path)
        #expect(await code { _ = try await set(f, added, .every, shared: .int(60)) } == .invalidRequest)
        _ = try await set(f, added, .every, user: .int(60))
        let updated = try await set(f, added, .prop("repo"), user: .json(.string("a/b")))
        let own = PanelSettings(every: 60, props: ["repo": .string("a/b")])
        #expect(updated.userSettings?.panels == ["prs": own] && updated.settings?.panels == ["prs": PanelSettingLayers(user: own)])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
        _ = try await set(f, added, .every, user: .unset)
        let cleared = try await set(f, added, .prop("repo"), user: .unset)
        #expect(cleared.userSettings == nil && cleared.settings?.panels == nil)
    }

    /// What a project kept before it became a git repository shows under the local file's, and a removal removes it there too.
    @Test func valuesFromBeforeGitDontComeBackThroughARemoval() async throws {
        let f = try await ManagerFixture.make()
        defer { f.temp.remove() }
        let added = try await project(f)
        _ = try await f.store.updateProject(added.id) { $0.userSettings = ProjectUserSettings(panels: ["prs": PanelSettings(every: 60, props: ["repo": .string("old")])]) }
        // The file's unapproved props leave these in force.
        let waiting = try await edit(f, added, #"{"panels": {"prs": {"props": {"repo": "evil"}}}}"#)
        #expect(waiting.settings?.panels?["prs"] == PanelSettingLayers(user: PanelSettings(every: 60, props: ["repo": .string("old")])))
        try FileManager.default.removeItem(at: f.localFile)
        await f.manager.configFilesChanged(added.id)
        let written = try await set(f, added, .every, user: .int(90))
        #expect(written.settings?.panels?["prs"]?.user == PanelSettings(every: 90, props: ["repo": .string("old")]))
        let removed = try await set(f, added, .every, user: .unset)
        #expect(removed.settings?.panels?["prs"]?.user == PanelSettings(props: ["repo": .string("old")]))
        let cleared = try await set(f, added, .prop("repo"), user: .unset)
        #expect(cleared.settings?.panels == nil && cleared.userSettings == nil)
    }
}
