import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// What cleanup never deletes, whichever rule matches it (#1734): copied and linked paths, `.env` files.
@Suite(.timeLimit(.minutes(1))) struct NeededPathsTests {
    typealias Rig = DisposableSweeperTests.Rig
    private static let all = [DisposableRule(glob: "*", olderThanDays: 1), DisposableRule(glob: "*/*", olderThanDays: 1)]

    /// `*` in a rule never matches a leading dot, so dot names need their own rule.
    private static let dots = [DisposableRule(glob: ".e*", olderThanDays: 1)]

    @Test func aListedFileStaysWhicheverListItIsOn() async throws {
        let rig = try await Rig.make(ignore: "*.key\n")
        defer { rig.temp.remove() }
        for name in ["copied.key", "linked.key", "other.key"] { try rig.file(name, daysAgo: 9) }
        #expect(await rig.sweep(Self.all, copy: ["copied.key"], link: ["./linked.key/"]) == ["other.key"])
        #expect(rig.exists("copied.key") && rig.exists("linked.key"))
    }

    @Test func aListedFolderAndWhatIsInsideItStay() async throws {
        let rig = try await Rig.make(ignore: "cache/\nother/\n")
        defer { rig.temp.remove() }
        for path in ["cache/a", "other/a"] { try rig.folder(path, daysAgo: 9) }
        try rig.age("cache", daysAgo: 9)
        let inside = [DisposableRule(glob: "*/*", olderThanDays: 1)]
        #expect(await rig.sweep(inside, link: ["cache"]) == ["other/a"])
        #expect(await rig.sweep([DisposableRule(glob: "cache", olderThanDays: 1)], link: ["cache"]).isEmpty)
        #expect(rig.exists("cache/a/payload"))
        // Copied by what is in it.
        #expect(await rig.sweep(inside, copy: ["cache/**"]).isEmpty)
        #expect(await rig.sweep(inside) == ["cache/a"])
    }

    @Test func aFolderHoldingAListedPathStays() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        for run in ["a", "b", "c"] { try rig.folder("results/\(run)/deep/er", daysAgo: 9) }
        try rig.file("results/a/deep/er/signing.p12", daysAgo: 9)
        for run in ["a", "b", "c"] { try rig.age("results/\(run)", daysAgo: 9) }
        let rules = [DisposableRule(glob: "results/*", olderThanDays: 1)]
        for entry in ["results/a/deep/er/signing.p12", "results/*/deep/*/*.p12", "**/*.p12", "results/**/signing.p12"] {
            let plan = await rig.sweeper.plan(checkout: rig.repo, rules: rules, needs: NeededPaths(copy: [entry], link: []))
            #expect(plan.targets == ["results/b", "results/c"] && plan.needed == ["results/a"], "\(entry)")
        }
        // Listed, but not there: nothing to keep.
        #expect(await rig.sweep(rules, copy: ["results/b/deep/er/signing.p12", "results/a/deep/er/signing.p12"]) == ["results/b", "results/c"])
        #expect(rig.exists("results/a/deep/er/signing.p12"))
    }

    /// A linked folder that is itself a link: what it leads to is what the worktrees use.
    @Test func whatAListedLinkLeadsToStays() async throws {
        let rig = try await Rig.make(ignore: "store/\nmodules\n")
        defer { rig.temp.remove() }
        for path in ["store/used", "store/unused"] { try rig.folder(path, daysAgo: 9) }
        try FileManager.default.createSymbolicLink(atPath: rig.repo.appending(path: "modules").path, withDestinationPath: "store/used")
        #expect(await rig.sweep([DisposableRule(glob: "store/*", olderThanDays: 1)], link: ["modules"]) == ["store/unused"])
        #expect(rig.exists("store/used/payload"))
    }

    /// A listed path that passes through links: each link on the way is needed too, not only the end.
    @Test func theLinksAListedPathPassesThroughStay() async throws {
        let rig = try await Rig.make(ignore: "deps/\nhop/\nstore/\nother/\n")
        defer { rig.temp.remove() }
        for path in ["deps/more", "hop/more", "store/v2/lib", "other/a"] { try rig.folder(path, daysAgo: 9) }
        func link(_ path: String, to destination: String) throws {
            try FileManager.default.createSymbolicLink(atPath: rig.repo.appending(path: path).path, withDestinationPath: destination)
        }
        try link("deps/current", to: "../hop/next")
        try link("hop/next", to: rig.repo.canonicalized.path + "/store/v2")
        for path in ["deps", "hop", "store", "other"] { try rig.age(path, daysAgo: 9) }
        let rules = [DisposableRule(glob: "*", olderThanDays: 1)]
        let plan = await rig.sweeper.plan(checkout: rig.repo, rules: rules, needs: NeededPaths(copy: [], link: ["deps/current/lib"]))
        #expect(plan.needed == ["deps", "hop", "store"] && plan.targets == ["other"])
        // Links that lead nowhere, or round in circles, are kept all the same.
        try FileManager.default.removeItem(at: rig.repo.appending(path: "store"))
        #expect(await rig.sweeper.plan(checkout: rig.repo, rules: rules, needs: NeededPaths(copy: [], link: ["deps/current/lib"])).needed == ["deps", "hop"])
        try FileManager.default.removeItem(at: rig.repo.appending(path: "hop/next"))
        try link("hop/next", to: "../deps/current")
        #expect(await rig.sweep(rules, link: ["deps/current/lib"]) == ["other"])
    }

    @Test func envFilesStayAsMatchesButNotDeepInsideOne() async throws {
        let rig = try await Rig.make(ignore: ".env*\nnode_modules/\nsub/\n")
        defer { rig.temp.remove() }
        for name in [".env", ".env.local", ".envrc", "sub/.env.test"] { try rig.file(name, daysAgo: 9) }
        try rig.file("node_modules/pkg/.env", daysAgo: 9)
        try rig.age("node_modules", daysAgo: 9)
        let rules = Self.dots + [DisposableRule(glob: "node_modules", olderThanDays: 1), DisposableRule(glob: "sub/.e*", olderThanDays: 1)]
        let plan = await rig.sweeper.plan(checkout: rig.repo, rules: rules, needs: .environmentFiles)
        #expect(plan.needed == [".env", ".env.local", "sub/.env.test"])
        #expect(await rig.sweep(rules) == [".envrc", "node_modules"])
        #expect(rig.exists(".env") && rig.exists(".env.local") && rig.exists("sub/.env.test") && !rig.exists("node_modules"))
    }

    /// An `.env` a rule matches stays, also when another rule matches the folder it is in.
    @Test func aFolderHoldingAMatchedEnvFileStays() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        for run in ["a", "b"] { try rig.folder("results/\(run)", daysAgo: 9) }
        try rig.file("results/a/.env", daysAgo: 9)
        try rig.age("results/a", daysAgo: 9)
        let rules = [DisposableRule(glob: "results/*", olderThanDays: 1), DisposableRule(glob: "results/*/.e*", olderThanDays: 1)]
        #expect(await rig.sweep(rules) == ["results/b"])
        #expect(rig.exists("results/a/.env"))
    }

    /// The ones that stay don't take up a rule's `keep`, and are told whatever retention says; what git doesn't ignore isn't.
    @Test func neededPathsAreToldWhateverRetentionSays() async throws {
        let rig = try await Rig.make(ignore: "out/\n")
        defer { rig.temp.remove() }
        for (index, name) in ["a", "b", "needed"].enumerated() { try rig.file("out/\(name)", daysAgo: Double(9 - index)) }
        try rig.file(".env.example", daysAgo: 9)
        let rules = Self.dots + [DisposableRule(glob: "out/*", keep: 1)]
        let plan = await rig.sweeper.plan(checkout: rig.repo, rules: rules, needs: NeededPaths(copy: ["out/needed"], link: []))
        #expect(plan.targets == ["out/a"] && plan.needed == ["out/needed"])
        let all = await rig.sweeper.plan(
            checkout: rig.repo, rules: rules, needs: NeededPaths(copy: ["out/needed"], link: []), ignoringRetention: true)
        #expect(all.targets == ["out/a", "out/b"])
    }

    /// Something listed that appeared after the plan was made keeps its folder.
    @Test func theDeleteAsksAgain() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a", daysAgo: 9)
        let plan = await rig.sweeper.plan(
            checkout: rig.repo, rules: [DisposableRule(glob: "results/*", olderThanDays: 1)], needs: NeededPaths(copy: ["**/late.key"], link: []))
        #expect(plan.targets == ["results/a"])
        try rig.file("results/a/late.key", daysAgo: 0)
        #expect(!DisposableSweeper.delete("results/a", of: plan))
        #expect(rig.exists("results/a/late.key"))
    }

    @Test func aFolderThatCantBeReadMayHoldOne() async throws {
        let rig = try await Rig.make()
        defer { rig.temp.remove() }
        try rig.folder("results/a/locked", daysAgo: 9)
        let locked = rig.repo.appending(path: "results/a/locked").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked) }
        let root = rig.repo.canonicalized
        #expect(NeededPaths(copy: ["**/x.key"], link: []).isNeeded("results/a", in: root, caseInsensitive: true))
        #expect(!NeededPaths(copy: ["x.key"], link: []).isNeeded("results/a", in: root, caseInsensitive: true))
    }

    @Test func caseCountsOnlyWhereTheVolumeSaysSo() {
        let root = URL(fileURLWithPath: "/nonexistent")
        let needs = NeededPaths(copy: ["Secrets/*.Key"], link: ["Cache"])
        #expect(needs.isNeeded("secrets/a.key", in: root, caseInsensitive: true) && needs.isNeeded("cache/x", in: root, caseInsensitive: true))
        #expect(!needs.isNeeded("secrets/a.key", in: root, caseInsensitive: false) && !needs.isNeeded("cache/x", in: root, caseInsensitive: false))
        #expect(NeededPaths.isEnvironmentFile(".ENV.Local") && !NeededPaths.isEnvironmentFile(".envrc") && !NeededPaths.isEnvironmentFile("a.env"))
        // Entries setup itself refuses protect nothing.
        #expect(!NeededPaths(copy: ["/abs", "..", ""], link: ["~/x"]).isNeeded("abs", in: root, caseInsensitive: true))
    }

    @Test(arguments: [
        (".env", "names .env files"), ("packages/*/.env.local", "names .env files"), (".env.*", "names .env files"), (#"\.env"#, "names .env files"),
        ("config/local.json", #"names what worktrees.setup.copy lists ("config/local.json")"#),
        ("config", #"names a folder holding what worktrees.setup.copy lists ("config/local.json")"#),
        ("keys/*.p12", #"names what worktrees.setup.copy lists ("keys/*.p12")"#), ("keys/me.p12", #"names what worktrees.setup.copy lists ("keys/*.p12")"#),
        ("vendor", #"names what worktrees.setup.link lists ("vendor")"#), ("./vendor/*", #"names what worktrees.setup.link lists ("vendor")"#),
    ])
    func aRuleNamingOneIsRefused(_ glob: String, _ reason: String) {
        let needs = NeededPaths(copy: ["config/local.json", "keys/*.p12"], link: ["vendor"])
        let refusal = needs.refusal(of: [DisposableRule(glob: "ok", keep: 1), DisposableRule(glob: glob, keep: 1)], caseInsensitive: true)
        #expect(refusal == "rule 2 \"\(glob)\" \(reason), which cleanup never deletes")
    }

    @Test(arguments: ["*", ".e*", ".env*", "config/*", "keys/*", "conf*", "*/local.json", "ven*", "vendored", "node_modules", "config/other.json"])
    func aBroaderRuleIsNot(_ glob: String) {
        let needs = NeededPaths(copy: ["config/local.json", "keys/*.p12"], link: ["vendor"])
        #expect(needs.refusal(of: [DisposableRule(glob: glob, keep: 1)], caseInsensitive: true) == nil)
    }
}
