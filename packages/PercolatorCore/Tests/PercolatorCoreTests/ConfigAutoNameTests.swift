import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConfigAutoNameTests {
    typealias Fixture = ConfigTests.Fixture

    private static let ticket = #"{"pattern": "(?<id>[A-Z]+-\\d+)", "label": "Ticket"}"#
    private static let ticketWithResolve = #"{"pattern": "(?<id>[A-Z]+-\\d+)", "resolve": ["gh", "issue", "view", "$id"]}"#

    private func autoName(_ body: String) -> String { #"{"sessions": {"autoName": \#(body)}}"# }

    @Test func defaultsApplyWithoutConfig() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.autoName == ResolvedAutoName(enabled: true, models: ["apple", "cheapest"], instructions: nil, references: []))
        #expect(config.autoName.retitleTurns == ResolvedAutoName.defaultRetitleTurns)
        // Unset references match the built-in issue reference (#582); what is configured (and shown in Settings) stays empty.
        #expect(config.autoName.matchReferences == ResolvedAutoName.builtInReferences)
    }

    @Test func anEmptyReferencesListTurnsTheBuiltInOff() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": []}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.autoName.matchReferences.isEmpty)
    }

    @Test func configuredReferencesReplaceTheBuiltIn() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [\#(Self.ticket)]}"#), to: f.global)
        let (config, _) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.matchReferences.map(\.pattern) == [#"(?<id>[A-Z]+-\d+)"#])
    }

    @Test(arguments: [(0, 0), (1, 1), (10, 10), (99, 10), (-2, 0)])
    func retitleTurnsIsClamped(raw: Int, expected: Int) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"retitleTurns": \#(raw)}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.autoName.retitleTurns == expected)
    }

    @Test func repoLayerOverridesGlobalRetitleTurns() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"retitleTurns": 5}"#), to: f.global)
        try f.write(autoName(#"{"retitleTurns": 0}"#), to: f.repoFile)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).config.autoName.retitleTurns == 0)
        try f.write(autoName(#"{"model": "opus"}"#), to: f.repoFile)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).config.autoName.retitleTurns == 5)
    }

    @Test func olderConfigWithSessionsButNoAutoNameStillLoads() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"sessions": {"defaultWorkspace": "root"}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.defaultWorkspace == .root)
        #expect(config.autoName.enabled && config.autoName.models == ["apple", "cheapest"])
    }

    @Test func globalSetsAllFields() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"enabled": false, "model": "sonnet", "instructions": "Be short", "references": [\#(Self.ticketWithResolve)]}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.autoName.enabled == false)
        #expect(config.autoName.models == ["sonnet"])
        #expect(config.autoName.instructions == "Be short")
        #expect(config.autoName.references == [ReferenceConfig(pattern: #"(?<id>[A-Z]+-\d+)"#, label: nil, resolve: ["gh", "issue", "view", "$id"])])
    }

    @Test func repoOverridesEnabledModelAndReplacesReferences() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"enabled": true, "model": "haiku", "instructions": "G", "references": [\#(Self.ticket), {"pattern": "(?<id>#\\d+)"}]}"#), to: f.global)
        try f.write(autoName(#"{"enabled": false, "model": "opus", "references": [{"pattern": "(?<id>PR-\\d+)"}]}"#), to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        #expect(config.autoName.enabled == false)
        #expect(config.autoName.models == ["opus"])
        #expect(config.autoName.instructions == "G")
        #expect(config.autoName.references.map(\.pattern) == [#"(?<id>PR-\d+)"#])
    }

    @Test func laterLayerWinsAndUnsetFieldsFallThrough() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"model": "sonnet", "references": [\#(Self.ticket)]}"#), to: f.repoFile)
        try f.write(autoName(#"{"model": "opus"}"#), to: f.localFile)
        let (config, _) = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(config.autoName.models == ["opus"])
        #expect(config.autoName.references.count == 1)
    }

    @Test func repoInstructionsAreDroppedWithAnIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"instructions": "global"}"#), to: f.global)
        try f.write(autoName(#"{"instructions": "from repo"}"#), to: f.repoFile)
        try f.write(autoName(#"{"instructions": "from local"}"#), to: f.localFile)
        let (config, issues) = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(config.autoName.instructions == "global")
        let messages = issues.map(\.message).filter { $0.contains(#""sessions.autoName.instructions" is only allowed in the global config"#) }
        #expect(messages.count == 2)
    }

    @Test(arguments: ["spawnBudget", "maxLiveChildren", "planApproval"])
    func repoSpawnConsentKeysAreDroppedWithAnIssue(key: String) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let value = key == "planApproval" ? #""allow""# : "40"
        try f.write(#"{"sessions": {"\#(key)": \#(value)}}"#, to: f.repoFile)
        try f.write(#"{"sessions": {"\#(key)": \#(value)}}"#, to: f.localFile)
        let (config, issues) = ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo)
        #expect(config.planApproval == .ask, "a repo can't let its agent start sessions unasked")
        #expect(config.maxLiveChildren == LiveChildrenCap.defaultValue, "nor raise how many may run")
        #expect(issues.map(\.message).filter { $0.contains(#""sessions.\#(key)" is only allowed in the global config"#) }.count == 2)
    }

    @Test func theLiveChildrenCapDefaultsClampsAndFallsBackToTheOldBudget() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.maxLiveChildren == LiveChildrenCap.defaultValue)
        for (written, resolved) in [(0, 1), (-4, 1), (999, SpawnPlan.maxItems), (7, 7)] {
            try f.write(#"{"sessions": {"maxLiveChildren": \#(written)}}"#, to: f.global)
            #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.maxLiveChildren == resolved)
        }
        try f.write(#"{"sessions": {"spawnBudget": 3}}"#, to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.maxLiveChildren == 3)
        try f.write(#"{"sessions": {"spawnBudget": 3, "maxLiveChildren": 6}}"#, to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.maxLiveChildren == 6)
    }

    @Test func aMistakenPlanApprovalReadsAskWithAnIssueAndKeepsTheLayer() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(#"{"sessions": {"planApproval": "always", "maxLiveChildren": 5}}"#, to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: nil)
        #expect(config.planApproval == .ask && config.maxLiveChildren == 5)
        #expect(issues.contains { $0.message == ConfigLoader.planApprovalInvalid })
        try f.write(#"{"sessions": {"planApproval": "allow"}}"#, to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: nil).config.planApproval == .allow)
    }

    @Test func repoInstructionsDoNotChangeTheTrustHash() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"instructions": "from repo"}"#), to: f.repoFile)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.trust.hash == nil)
        #expect(result.config.autoName.instructions == nil)
    }

    @Test func untrustedRepoResolveIsStrippedListedAndHonouredOnceApproved() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [\#(Self.ticketWithResolve)]}"#), to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let result = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.autoName.references == [ReferenceConfig(pattern: #"(?<id>[A-Z]+-\d+)"#, label: nil, resolve: nil)])
        #expect(result.trust.items.map(\.key) == ["sessions.autoName.references.0.resolve"])
        #expect(result.trust.items.map(\.value) == ["gh issue view $id"])
        #expect(result.trust.items.allSatisfy { $0.file == ".percolator.json" })
        #expect(result.trust.hash != nil && !result.trust.honoured)
        #expect(result.issues.contains { $0.message.contains("sessions.autoName.references[0].resolve") })

        let approved = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: result.trust.hash)
        #expect(approved.trust.honoured)
        #expect(approved.config.autoName.references.first?.resolve == ["gh", "issue", "view", "$id"])
        #expect(approved.issues.isEmpty)
    }

    @Test func changingResolveRevokesApproval() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [\#(Self.ticketWithResolve)]}"#), to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let hash = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        for argv in [#"["gh", "issue", "view", "$id", "--json", "title"]"#, #"["curl", "evil.example"]"#, #"["gh issue view $id"]"#] {
            try f.write(autoName(#"{"references": [{"pattern": "(?<id>[A-Z]+-\\d+)", "resolve": \#(argv)}]}"#), to: f.repoFile)
            let result = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: hash)
            #expect(!result.trust.honoured, "\(argv)")
            #expect(result.config.autoName.references.first?.resolve == nil)
        }
    }

    @Test func untrackedLocalLayerResolveNeedsItsPinAndTrackedOneIsGated() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [\#(Self.ticketWithResolve)]}"#), to: f.localFile)
        let loader = ConfigLoader(paths: f.paths)
        // #517: the daemon never writes `resolve`, so an untracked file's argv runs only once the person approved it.
        let unpinned = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: .person(approvedHash: nil), approvedHash: nil)
        #expect(unpinned.config.autoName.references.first?.resolve == nil)
        #expect(unpinned.trust.local.items.map(\.key) == ["sessions.autoName.references.0.resolve"])
        let untracked = loader.loadWithTrust(repositoryRoot: f.repo, localLayer: loader.approvedLocal(f.repo), approvedHash: nil)
        #expect(untracked.config.autoName.references.first?.resolve == ["gh", "issue", "view", "$id"])
        #expect(untracked.trust.local.honoured && untracked.trust.shared.items.isEmpty && untracked.issues.isEmpty)
        let tracked = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(tracked.config.autoName.references.first?.resolve == nil)
        #expect(tracked.trust.items.map(\.file) == [".percolator.local.json"])
    }

    @Test func globalResolveNeedsNoTrust() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [\#(Self.ticketWithResolve)]}"#), to: f.global)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.autoName.references.first?.resolve == ["gh", "issue", "view", "$id"])
        #expect(result.trust.hash == nil)
    }

    @Test func invalidPatternIsDroppedWithAnIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [{"pattern": "(?<id>"}, \#(Self.ticket)]}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.references.map(\.label) == ["Ticket"])
        #expect(issues.count == 1)
        #expect(issues.first?.message.contains("Invalid pattern") == true)
        #expect(issues.first?.file == f.paths.configFile.path)
    }

    @Test func patternWithoutIdGroupIsDroppedWithAnIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [{"pattern": "[A-Z]+-\\d+"}, {"pattern": "(?<num>\\d+)"}]}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.references.isEmpty)
        #expect(issues.count == 2)
        #expect(issues.allSatisfy { $0.message.contains("needs an (?<id>…) group") })
    }

    @Test func emptyResolveArgvIsDroppedWithAnIssueKeepingThePattern() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [{"pattern": "(?<id>\\d+)", "resolve": []}, {"pattern": "(?<id>x)", "resolve": [""]}]}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.references.map(\.resolve) == [nil, nil])
        #expect(config.autoName.references.count == 2)
        #expect(issues.count == 2)
        #expect(issues.allSatisfy { $0.message.contains("resolve") })
    }

    @Test func invalidRepoReferenceIsDroppedEvenWhenTrusted() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": [{"pattern": "(", "resolve": ["x"]}]}"#), to: f.repoFile)
        let loader = ConfigLoader(paths: f.paths)
        let hash = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: nil).trust.hash
        let result = loader.loadWithTrust(repositoryRoot: f.repo, approvedHash: hash)
        #expect(result.config.autoName.references.isEmpty)
        #expect(result.issues.contains { $0.message.contains("Invalid pattern") })
    }

    @Test func wrongTypesSkipTheLayerWithAnIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"references": "nope", "enabled": "yes"}"#), to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.contains { $0.message.hasPrefix("Invalid config") })
        #expect(config.autoName == ResolvedAutoName(enabled: true, models: ["apple", "cheapest"], instructions: nil, references: []))
    }

    @Test(arguments: [#""3""#, "2.5", "true", "[1]"])
    func nonIntegerRetitleTurnsSkipsTheLayerWithAnIssue(raw: String) throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"retitleTurns": \#(raw)}"#), to: f.repoFile)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.contains { $0.message.hasPrefix("Invalid config") })
        #expect(config.autoName.retitleTurns == ResolvedAutoName.defaultRetitleTurns)
    }

    @Test func aHugeReferenceListStillLoadsAndGatesEveryResolve() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let entries = (0..<500).map { #"{"pattern": "(?<id>T\#($0)-\\d+)", "resolve": ["tool", "\#($0)"]}"# }.joined(separator: ",")
        try f.write(autoName("{\"references\": [\(entries)]}"), to: f.repoFile)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.autoName.references.count == ConfigLoader.maxReferences)
        #expect(result.issues.contains { $0.message.contains("only the first 16 of 500") })
        #expect(result.config.autoName.references.allSatisfy { $0.resolve == nil })
        #expect(result.trust.items.count == 500)
    }

    @Test func exactlySixteenReferencesRaiseNoIssue() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let entries = (0..<16).map { #"{"pattern": "(?<id>T\#($0)-\\d+)"}"# }.joined(separator: ",")
        try f.write(autoName("{\"references\": [\(entries)]}"), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.references.count == 16 && issues.isEmpty)
    }

    @Test func seventeenReferencesKeepTheFirstSixteenAndReportOnce() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        let entries = (0..<17).map { #"{"pattern": "(?<id>T\#($0)-\\d+)"}"# }.joined(separator: ",")
        try f.write(autoName("{\"references\": [\(entries)]}"), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.references.count == 16)
        #expect(config.autoName.references.last?.pattern == #"(?<id>T15-\d+)"#)
        #expect(issues.count == 1)
    }

    @Test func patternsAreValidatedWithTheMatchersEngine() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        // `{,3}` is invalid in ICU (the matcher's engine); `\\K` is not supported by Swift Regex but ICU accepts it.
        try f.write(autoName(#"{"references": [{"pattern": "(?<id>\\d+){,3}"}, {"pattern": "(?<id>\\d+)(?=x)"}, {"pattern": "a\\Kb(?<id>\\d+)"}]}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(config.autoName.references.map(\.pattern) == [#"(?<id>\d+)(?=x)"#, #"a\Kb(?<id>\d+)"#])
        #expect(issues.count == 1 && issues.first?.message.contains("Invalid pattern") == true)
    }

    // MARK: model (a string or a list)

    @Test func modelListKeepsItsOrderTrimmedWithEmptiesDropped() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"model": [" Apple ", "", "  ", "haiku\n"]}"#), to: f.global)
        let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
        #expect(issues.isEmpty)
        // Case is kept (the `apple` token is matched case-insensitively where it is used).
        #expect(config.autoName.models == ["Apple", "haiku"])
    }

    @Test func legacyHaikuEntriesStillDecode() throws {
        for (model, expected) in [(#""haiku""#, ["haiku"]), (#"["apple", "haiku"]"#, ["apple", "haiku"])] {
            let f = try Fixture()
            defer { f.temp.remove() }
            try f.write(autoName(#"{"model": \#(model)}"#), to: f.global)
            let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
            #expect(issues.isEmpty && config.autoName.models == expected, "\(model)")
        }
    }

    @Test func aModelStringIsAOneEntryList() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"model": "apple"}"#), to: f.global)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).config.autoName.models == ["apple"])
    }

    @Test func anEmptyModelOrListFallsBackToTheDefault() throws {
        for model in [#""""#, #""  ""#, "[]", #"["", " "]"#] {
            let f = try Fixture()
            defer { f.temp.remove() }
            try f.write(autoName(#"{"model": \#(model)}"#), to: f.global)
            let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
            #expect(issues.isEmpty, "\(model)")
            #expect(config.autoName.models == ["apple", "cheapest"], "\(model)")
        }
    }

    @Test func aModelOfTheWrongTypeSkipsTheLayerWithAnIssue() throws {
        for model in ["5", "true", "[1]", #"["apple", 2]"#, #"[["apple"]]"#, #"{"name": "apple"}"#] {
            let f = try Fixture()
            defer { f.temp.remove() }
            try f.write(autoName(#"{"model": "sonnet"}"#), to: f.global)
            try f.write(autoName(#"{"model": \#(model), "enabled": false}"#), to: f.repoFile)
            let (config, issues) = ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo)
            #expect(issues.contains { $0.message.hasPrefix("Invalid config") && $0.file == f.repoFile.path }, "\(model)")
            // The whole repo layer is skipped: the global model and the default `enabled` stay.
            #expect(config.autoName.models == ["sonnet"] && config.autoName.enabled, "\(model)")
        }
    }

    @Test func aLaterLayersModelReplacesTheEarlierOneWholesale() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"model": ["apple", "haiku"]}"#), to: f.global)
        try f.write(autoName(#"{"model": "opus"}"#), to: f.repoFile)
        #expect(ConfigLoader(paths: f.paths).load(repositoryRoot: f.repo).config.autoName.models == ["opus"])
        try f.write(autoName(#"{"model": ["sonnet", "apple"]}"#), to: f.localFile)
        #expect(ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo).config.autoName.models == ["sonnet", "apple"])
        // A layer without `model` lets the earlier list through.
        try f.write(autoName(#"{"enabled": true}"#), to: f.localFile)
        #expect(ConfigLoader(paths: f.paths).loadApprovingLocal(repositoryRoot: f.repo).config.autoName.models == ["opus"])
    }

    /// A repo may name a flag-like model; it resolves as written (not gated) and `ProviderNameGenerator` refuses it at launch
    /// (`ProviderNameGeneratorTests.aModelThatLooksLikeAFlagNeverLaunches`).
    @Test func aRepoFlagLikeModelResolvesUngated() throws {
        let f = try Fixture()
        defer { f.temp.remove() }
        try f.write(autoName(#"{"model": ["-x", "haiku"]}"#), to: f.repoFile)
        let result = ConfigLoader(paths: f.paths).loadWithTrust(repositoryRoot: f.repo, approvedHash: nil)
        #expect(result.config.autoName.models == ["-x", "haiku"])
        #expect(result.trust.hash == nil && result.issues.isEmpty)
    }

    @Test func aModelListEncodesOneEntryAsAString() throws {
        let encoder = JSONEncoder()
        #expect(String(decoding: try encoder.encode(ModelList(["haiku"])), as: UTF8.self) == #""haiku""#)
        #expect(String(decoding: try encoder.encode(ModelList(["apple", "haiku"])), as: UTF8.self) == #"["apple","haiku"]"#)
        let decoded = try JSONDecoder().decode([ModelList].self, from: Data(#"["haiku", ["apple", "haiku"]]"#.utf8))
        #expect(decoded == [["haiku"], ["apple", "haiku"]])
    }
}
