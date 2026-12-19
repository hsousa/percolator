import Foundation
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
import Testing
@testable import PercolatorCore

/// Codex account directories (#225): `CODEX_HOME` is the credential directory, seeded by symlink from `~/.codex`.
@Suite(.timeLimit(.minutes(1))) struct CodexAccountSeedingTests {
    private let fm = FileManager.default

    private func sharedFiles(_ f: AccountFixture, _ names: [String] = ["config.toml", "auth.json", "history.jsonl"], directories: [String] = ["rules", "skills", "sessions"]) throws {
        try fm.createDirectory(at: f.sharedCodex, withIntermediateDirectories: true)
        for name in names { try Data("x".utf8).write(to: f.sharedCodex.appending(path: name)) }
        for name in directories { try fm.createDirectory(at: f.sharedCodex.appending(path: name), withIntermediateDirectories: true) }
    }

    private func isLink(_ url: URL) -> Bool { (try? fm.destinationOfSymbolicLink(atPath: url.path)) != nil }

    @Test func createLinksOnlyTheSharedConfigRulesAndSkills() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        for name in ["config.toml", "rules", "skills"] {
            #expect(try fm.destinationOfSymbolicLink(atPath: directory.appending(path: name).path) == f.sharedCodex.appending(path: name).path)
        }
        for name in ["auth.json", "history.jsonl", "sessions", "config"] {
            #expect(!fm.fileExists(atPath: directory.appending(path: name).path), "\(name)")
        }
    }

    /// ADR 0054: the whole allowlist (instructions, prompts, plugins too) is linked; session state never is.
    @Test func createLinksTheWholeAllowlistAndNothingElse() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(
            f, ["config.toml", "AGENTS.md", "AGENTS.override.md", "auth.json", "history.jsonl", "state_5.sqlite"],
            directories: ["rules", "skills", "prompts", "plugins", "sessions", "archived_sessions", "log"])
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        let shared = ["AGENTS.md", "AGENTS.override.md", "config.toml", "plugins", "prompts", "rules", "skills"]
        #expect(AccountStore.codexShared.sorted() == shared)
        for name in shared {
            #expect(try fm.destinationOfSymbolicLink(atPath: directory.appending(path: name).path) == f.sharedCodex.appending(path: name).path, "\(name)")
        }
        #expect(try fm.contentsOfDirectory(atPath: directory.path).sorted() == shared)
    }

    /// A link into `~/.codex` for an entry off the allowlist (an older daemon, a hand-made link) is dropped.
    @Test func linksIntoTheSharedHomeOffTheAllowlistAreDropped() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        try fm.createSymbolicLink(at: directory.appending(path: "sessions"), withDestinationURL: f.sharedCodex.appending(path: "sessions"))
        try fm.createSymbolicLink(at: directory.appending(path: "history.jsonl"), withDestinationURL: f.sharedCodex.appending(path: "history.jsonl"))
        _ = try await s.ensureConfigDir(account.id)
        #expect(!isLink(directory.appending(path: "sessions")))
        #expect(!isLink(directory.appending(path: "history.jsonl")))
        #expect(!fm.fileExists(atPath: directory.appending(path: "sessions").path))
    }

    @Test func aMissingSharedDirectorySeedsNothingAndStillCreates() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        #expect(try fm.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func onlyTheSharedEntriesThatExistAreLinked() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f, ["config.toml"], directories: [])
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        #expect(try fm.contentsOfDirectory(atPath: directory.path).sorted() == ["config.toml"])
    }

    @Test func danglingAndRetargetedLinksAreDroppedAndRelinked() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f, ["config.toml"], directories: [])
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        // rules: dangling link to a shared entry that never existed; config.toml: points elsewhere; auth.json: a link.
        try fm.createSymbolicLink(at: directory.appending(path: "rules"), withDestinationURL: f.sharedCodex.appending(path: "rules"))
        try fm.removeItem(at: directory.appending(path: "config.toml"))
        try fm.createSymbolicLink(at: directory.appending(path: "config.toml"), withDestinationURL: f.base.appending(path: "elsewhere"))
        try fm.createSymbolicLink(at: directory.appending(path: "auth.json"), withDestinationURL: f.sharedCodex.appending(path: "config.toml"))
        _ = try await s.ensureConfigDir(account.id)
        #expect(!isLink(directory.appending(path: "rules")))
        #expect(!fm.fileExists(atPath: directory.appending(path: "rules").path))
        #expect(try fm.destinationOfSymbolicLink(atPath: directory.appending(path: "config.toml").path) == f.sharedCodex.appending(path: "config.toml").path)
        #expect(!isLink(directory.appending(path: "auth.json")))
    }

    @Test func aLinkWhoseSharedTargetWasRemovedIsDropped() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f, ["config.toml"], directories: [])
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        try fm.removeItem(at: f.sharedCodex.appending(path: "config.toml"))
        _ = try await s.ensureConfigDir(account.id)
        #expect(!isLink(directory.appending(path: "config.toml")))
    }

    @Test func aRealFileOrDirectoryIsNeverOverwritten() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        try fm.removeItem(at: directory.appending(path: "config.toml"))
        try Data("mine".utf8).write(to: directory.appending(path: "config.toml"))
        try fm.removeItem(at: directory.appending(path: "skills"))
        try fm.createDirectory(at: directory.appending(path: "skills"), withIntermediateDirectories: false)
        try Data("login".utf8).write(to: directory.appending(path: "auth.json"))
        _ = try await s.ensureConfigDir(account.id)
        #expect(try String(contentsOf: directory.appending(path: "config.toml"), encoding: .utf8) == "mine")
        #expect(!isLink(directory.appending(path: "config.toml")))
        #expect(!isLink(directory.appending(path: "skills")))
        #expect(try String(contentsOf: directory.appending(path: "auth.json"), encoding: .utf8) == "login")
    }

    @Test func ensureIsIdempotentAndKeepsTheModeAndLinks() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        let first = try fm.contentsOfDirectory(atPath: directory.path).sorted()
        let returned = try await s.ensureConfigDir(account.id)
        #expect(returned.path == directory.path)
        #expect(try fm.contentsOfDirectory(atPath: directory.path).sorted() == first)
        #expect((try fm.attributesOfItem(atPath: directory.path)[.posixPermissions] as? Int) == 0o700)
    }

    @Test func repeatedEnsuresAfterDeletingTheDirectoryRecreateItConsistently() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        try fm.removeItem(at: directory)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<12 { group.addTask { _ = try await s.ensureConfigDir(account.id) } }
            try await group.waitForAll()
        }
        #expect(try fm.contentsOfDirectory(atPath: directory.path).sorted() == ["config.toml", "rules", "skills"])
    }

    @Test func unsafeOrUnknownIDsAreRefusedAndCreateNothing() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        for id in ["../escape", "a/b", "..", "", "ghost", Account.defaultID, "default:codex"] {
            await expectAccountError(.accountUnavailable) { try await s.ensureConfigDir(id) }
        }
        #expect(!fm.fileExists(atPath: f.base.appending(path: "escape").path))
        #expect(!fm.fileExists(atPath: f.root.appending(path: "codex").path))
    }

    @Test func aCreateThatFailsAfterTheDirectoryExistsRemovesItAndRegistersNothing() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        // Seeding succeeds, saving the registry fails.
        try f.database.blockWrites(to: .account)
        await #expect(throws: (any Error).self) { try await s.create(label: "Work", provider: .codex) }
        #expect(await s.list().isEmpty)
        #expect(!fm.fileExists(atPath: f.root.appending(path: "codex/work").path))
        // Shared content untouched.
        #expect(fm.fileExists(atPath: f.sharedCodex.appending(path: "config.toml").path))
    }

    @Test func removingTheAccountLeavesTheSharedCodexContentIntact() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        try Data("x".utf8).write(to: f.sharedCodex.appending(path: "skills/one.md"))
        let s = f.store(); await s.load()
        let account = try await s.create(label: "Work", provider: .codex)
        let directory = await s.credentialDirectory(account.id)
        #expect(isLink(directory.appending(path: "skills")))
        try await s.remove(account.id)
        #expect(!fm.fileExists(atPath: directory.path))
        for name in ["config.toml", "auth.json", "history.jsonl", "rules", "skills", "sessions", "skills/one.md"] {
            #expect(fm.fileExists(atPath: f.sharedCodex.appending(path: name).path), "\(name)")
        }
    }

    @Test func claudeSeedingIsUnchangedByCodexSeeding() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try sharedFiles(f)
        let s = f.store(); await s.load()
        let claude = try await s.create(label: "Claude work")
        let config = await s.configDirectory(claude.id)
        #expect(try fm.destinationOfSymbolicLink(atPath: config.appending(path: "settings.json").path) == f.shared.appending(path: "settings.json").path)
        #expect(fm.fileExists(atPath: config.appending(path: ".claude.json").path))
        #expect(!fm.fileExists(atPath: config.appending(path: ".credentials.json").path))
        #expect(!fm.fileExists(atPath: config.appending(path: "config.toml").path))
    }
}
