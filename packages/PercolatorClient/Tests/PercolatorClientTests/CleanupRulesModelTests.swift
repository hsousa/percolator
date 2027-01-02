import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1730: the Cleanup Rules row and its sheet's draft.
@MainActor @Suite(.timeLimit(.minutes(1))) struct CleanupRulesModelTests {
    private static let shared = [DisposableRule(glob: "out/*", keep: 5)]

    private static func project(user: [DisposableRule]? = nil, shared: [DisposableRule]? = nil) -> Project {
        var project = Fixtures.project()
        project.isGitRepository = true
        project.settings = ProjectSettings(entries: [.disposable: ProjectSettingEntry(
            user: user.map { .disposableRules($0) }, shared: shared.map { .disposableRules($0) }, inherited: .disposableRules([]))], sharedAvailable: true)
        return project
    }

    /// A store holding `project`, its daemon answering every setting write with `answer` (nil: the project).
    private func store(_ project: Project, answer: ProtocolError? = nil) async -> (DaemonStore, ScriptedLink) {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project])) { request in
            guard case .projectUpdateSetting = request else { return .accepted }
            return answer.map { .failure($0) } ?? .project(project)
        }
        return (await connected(link), link)
    }

    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    private func writes(_ link: ScriptedLink) -> [SettingChange?] {
        link.intents.compactMap { if case .projectUpdateSetting(let params) = $0, params.key == .disposable, params.shared == nil { params.user } else { nil } }
    }

    @Test func theRowCountsWhatAppliesAndNeedsADaemonWithTheKey() {
        #expect(CleanupRulesSettings(project: Self.project()).countText == "None")
        #expect(CleanupRulesSettings(project: Self.project(shared: Self.shared)).countText == "1 rule")
        #expect(CleanupRulesSettings(project: Self.project(user: Self.shared + [DisposableRule(glob: "b", keep: 1)], shared: Self.shared)).countText == "2 rules")
        #expect(CleanupRulesSettings(project: Self.project(user: [], shared: Self.shared)).rules.isEmpty)
        #expect(CleanupRulesSettings.shows(Self.project()))
        var old = Self.project()
        old.settings = ProjectSettings(sharedAvailable: true)
        #expect(!CleanupRulesSettings.shows(old))
        var plain = Self.project()
        plain.isGitRepository = false
        #expect(!CleanupRulesSettings.shows(plain))
        let scope = SettingScope(settings: Self.project(user: [], shared: Self.shared).settings, key: .disposable)
        #expect(scope.overrideLine == "Overrides Shared: 1 rule")
    }

    @Test func savingWritesTheEditedListToTheUserLayer() async {
        let project = Self.project(shared: Self.shared)
        let (store, link) = await store(project)
        let model = CleanupRulesModel(project: project, store: store)
        #expect(model.rows == [CleanupRulesModel.Row(id: 0, glob: "out/*", keep: "5", olderThanDays: "")])
        model.add()
        model.rows[1].glob = " tmp/* "
        model.rows[1].olderThanDays = " 3 "
        // A row left blank is no rule.
        model.add()
        #expect(await model.save())
        #expect(writes(link) == [.set(.rules(Self.shared + [DisposableRule(glob: "tmp/*", olderThanDays: 3)]))])
        await store.stop()
    }

    @Test func anUneditedListWritesNothing() async {
        let project = Self.project(shared: Self.shared)
        let (store, link) = await store(project)
        #expect(await CleanupRulesModel(project: project, store: store).save())
        #expect(writes(link).isEmpty)
        await store.stop()
    }

    /// An agent or another window changed the list while the sheet was open: Save never brings back what they removed.
    @Test func aListChangedElsewhereIsNotOverwritten() async {
        let project = Self.project(user: Self.shared)
        let (store, link) = await store(project)
        let model = CleanupRulesModel(project: project, store: store)
        link.emit(1, .projectUpserted(Self.project(user: [])))
        await waitUntil { store.lastSeq == 1 }
        #expect(await model.save(), "an unedited draft has nothing to lose")
        model.add()
        model.rows[1].glob = "tmp/*"
        model.rows[1].keep = "2"
        #expect(await !model.save())
        #expect(model.problem == "These rules changed while you were editing them. Cancel and open them again.")
        #expect(writes(link).isEmpty)
        await store.stop()
    }

    /// Emptying a shared list has to say so; emptying one's own goes back to the built-in none.
    @Test func removingEveryRuleOverridesSharedOnesAndClearsOnesOwn() async {
        for (project, expected) in [
            (Self.project(shared: Self.shared), SettingChange.set(.disposableRules([]))), (Self.project(user: Self.shared), .remove),
        ] {
            let (store, link) = await store(project)
            let model = CleanupRulesModel(project: project, store: store)
            model.remove(0)
            #expect(model.rows.isEmpty)
            #expect(await model.save())
            #expect(writes(link) == [expected])
            await store.stop()
        }
    }

    @Test(arguments: [
        (CleanupRulesModel.Row(id: 0, glob: "", keep: "1"), "Every rule needs a path."),
        (.init(id: 0, glob: "/tmp/x", keep: "1"), "“/tmp/x” isn’t a path inside the project."),
        (.init(id: 0, glob: "../x", keep: "1"), "“../x” isn’t a path inside the project."),
        (.init(id: 0, glob: "x"), "“x” needs a number to keep or an age in days, above 0."),
        (.init(id: 0, glob: "x", keep: "0"), "“x” needs a number to keep or an age in days, above 0."),
        (.init(id: 0, glob: "x", keep: "-1"), "“x”: numbers can’t be negative."),
        (.init(id: 0, glob: "x", olderThanDays: "1.5"), "“x”: use whole numbers."),
    ])
    func aRuleThatCantBeWrittenIsSaidUntilTheNextEdit(_ row: CleanupRulesModel.Row, _ problem: String) async {
        let project = Self.project()
        let (store, link) = await store(project)
        let model = CleanupRulesModel(project: project, store: store)
        model.rows = [row]
        #expect(await !model.save())
        #expect(model.problem == problem)
        #expect(writes(link).isEmpty)
        model.rows[0].glob = "y"
        #expect(model.problem == nil)
        await store.stop()
    }

    @Test func aRefusalStaysInTheSheet() async {
        let project = Self.project()
        let (store, _) = await store(project, answer: ProtocolError(code: .configFileInvalid, message: "broken file"))
        let model = CleanupRulesModel(project: project, store: store)
        model.rows = [.init(id: 0, glob: "x", keep: "1")]
        #expect(await !model.save())
        #expect((model.failure as? ProtocolError)?.code == .configFileInvalid && model.problem == nil && !model.isSaving)
        model.add()
        #expect(model.failure == nil)
        await store.stop()
    }

    /// #1734: what the saved rules match but never delete.
    @Test func theSheetSaysWhatTheRulesSkip() async {
        let project = Self.project(shared: Self.shared)
        for (answer, text) in [
            (DiskSkipped(paths: [".env.local", "config/a\nb"]), "These rules match files the project needs, which are never deleted: .env.local, config/ab."),
            (DiskSkipped(paths: (0..<120).map { "f\($0)" }),
             "These rules match files the project needs, which are never deleted: f0, f1, f2, f3, f4, f5, f6, f7, f8, f9 and 110 more."),
            (DiskSkipped(paths: nil), "Percolator deletes nothing in this project now, because it can’t read the project’s settings, git or the build queue."),
            (DiskSkipped(paths: []), nil),
        ] {
            let link = ScriptedLink(welcome: Fixtures.welcome(projects: [project])) { request in
                guard case .diskSkipped(DiskSkippedParams(projectID: project.id)) = request else { return .accepted }
                return .diskSkipped(answer)
            }
            let store = await connected(link)
            let model = CleanupRulesModel(project: project, store: store)
            #expect(model.skippedText == nil)
            await model.loadSkipped()
            #expect(model.skippedText == text)
            await store.stop()
        }
    }

    /// A host without the guard is never said to have it.
    @Test func onlyAHostWithTheGuardIsSaidToKeepEnvFiles() async {
        for (version, guarded) in [(ProtocolVersion.diskSkipped, true), (ProtocolVersion.diskSkipped - 1, false)] {
            var welcome = Fixtures.welcome(projects: [Self.project(shared: Self.shared)])
            welcome.protocolVersion = version
            let store = await connected(ScriptedLink(welcome: welcome) { _ in .accepted })
            let text = CleanupRulesModel(project: Self.project(shared: Self.shared), store: store).explanation
            #expect(text.contains("are never deleted") == guarded && text.contains("such as .env.") != guarded, "\(text)")
            await store.stop()
        }
    }

    @Test func withoutRulesOrAnAnswerNothingIsSaidAboutThem() async {
        let asked = { (link: ScriptedLink) in link.intents.contains { if case .diskSkipped = $0 { true } else { false } } }
        let (store, link) = await store(Self.project())
        let none = CleanupRulesModel(project: Self.project(), store: store)
        await none.loadSkipped()
        #expect(none.skippedText == nil && !asked(link))
        // `.accepted` is no answer to it.
        let model = CleanupRulesModel(project: Self.project(shared: Self.shared), store: store)
        await model.loadSkipped()
        #expect(model.skipped == nil && asked(link))
        await store.stop()
    }

    @Test func noMoreRulesThanTheDaemonTakes() async {
        let project = Self.project()
        let (store, _) = await store(project)
        let model = CleanupRulesModel(project: project, store: store)
        for _ in 0...DisposableRule.maxRules { model.add() }
        #expect(model.rows.count == DisposableRule.maxRules && !model.canAdd)
        model.remove(3)
        model.add()
        #expect(Set(model.rows.map(\.id)).count == DisposableRule.maxRules)
        await store.stop()
    }
}
