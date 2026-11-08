import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorCore

/// Per-provider accounts and defaults (#221) in `AccountStore`: the `defaultAccountIDs` map, its legacy Claude key,
/// provider-matched defaults and the `accounts/<provider>/<id>` layout.
@Suite(.timeLimit(.minutes(1))) struct ProviderAccountStoreTests {
    private static let codex: ProviderID = "codex"

    private func writeFile(_ f: AccountFixture, _ json: String) throws {
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: f.root.appending(path: "accounts.json"))
    }

    private func accountJSON(id: String, provider: String? = nil) -> String {
        let providerPart = provider.map { #","provider":"\#($0)""# } ?? ""
        return #"{"id":"\#(id)"\#(providerPart),"label":"\#(id)","needsReauth":false,"createdAt":"2026-01-01T00:00:00Z"}"#
    }

    private func raw(_ f: AccountFixture) throws -> [String: Any] {
        let data = try Data(contentsOf: f.root.appending(path: "accounts.json"))
        return try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Loading

    @Test func anOldFileWithOnlyTheLegacyKeyLoadsAsClaudes() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try writeFile(f, #"{"version":1,"accounts":[\#(accountJSON(id: "work"))],"retiredIDs":[],"defaultAccountID":"work"}"#)
        let s = f.store(); try await s.load()
        #expect(await s.defaultAccountID == "work")
        #expect(await s.defaultAccountIDs == [.claude: "work"])
        #expect(await s.defaultAccountID(for: Self.codex) == nil)
        #expect(await s.listing().defaultAccountID == "work")
    }

    @Test func theMapWinsOverTheLegacyKeyForClaude() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try writeFile(f, #"""
        {"version":1,"accounts":[\#(accountJSON(id: "a")),\#(accountJSON(id: "b")),\#(accountJSON(id: "c", provider: "codex"))],
         "defaultAccountID":"a","defaultAccountIDs":{"claude":"b","codex":"c"}}
        """#)
        let s = f.store(); try await s.load()
        #expect(await s.defaultAccountIDs == [.claude: "b", Self.codex: "c"])
    }

    @Test func aDefaultStoredAsDefaultIsDroppedAndADanglingOneLoadsAsStored() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try writeFile(f, #"{"version":1,"accounts":[],"defaultAccountID":"default","defaultAccountIDs":{"codex":"default","claude":"ghost"}}"#)
        let s = f.store(); try await s.load()
        // The map's Claude entry is kept as stored, even though no such account exists.
        #expect(await s.defaultAccountIDs == [.claude: "ghost"])
        #expect(await s.defaultAccountID(for: Self.codex) == nil)
    }

    @Test func aMalformedMapIsIgnoredAndTheLegacyKeyStillApplies() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try writeFile(f, #"{"version":1,"accounts":[],"defaultAccountID":"work","defaultAccountIDs":["claude","work"]}"#)
        let s = f.store(); try await s.load()
        #expect(await s.defaultAccountIDs == [.claude: "work"])

        try writeFile(f, #"{"version":1,"accounts":[],"defaultAccountIDs":{"codex":7}}"#)
        try await s.load()
        #expect(await s.defaultAccountIDs.isEmpty)
    }

    @Test func accountsWithAnUnsafeProviderAreDroppedOnLoad() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try writeFile(f, #"""
        {"version":1,"accounts":[\#(accountJSON(id: "ok", provider: "codex")),\#(accountJSON(id: "evil", provider: "../x")),
        \#(accountJSON(id: "empty", provider: ""))]}
        """#)
        let s = f.store(); try await s.load()
        #expect(await s.list().map(\.id) == ["ok"])
    }

    // MARK: Writing

    @Test func claudesDefaultIsWrittenToTheMapAndTheLegacyKey() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let work = try await s.create(label: "Work")
        try await s.setDefault(work.id)
        let object = try raw(f)
        #expect(object["defaultAccountID"] as? String == work.id)
        #expect(object["defaultAccountIDs"] as? [String: String] == ["claude": work.id])
    }

    @Test func clearingEveryDefaultOmitsBothKeys() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let work = try await s.create(label: "Work")
        try await s.setDefault(work.id)
        try await s.setDefault(nil)
        let object = try raw(f)
        #expect(object["defaultAccountID"] == nil)
        #expect(object["defaultAccountIDs"] == nil)
    }

    @Test func aNonClaudeDefaultDoesNotTouchTheLegacyKey() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let codex = try await s.create(label: "Personal", provider: Self.codex)
        try await s.setDefault(codex.id, provider: Self.codex)
        let object = try raw(f)
        #expect(object["defaultAccountID"] == nil)
        #expect(object["defaultAccountIDs"] as? [String: String] == ["codex": codex.id])
    }

    @Test func defaultsRoundTripAcrossInstancesAndUnknownProvidersSurviveAWrite() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try writeFile(f, #"{"version":1,"accounts":[\#(accountJSON(id: "w", provider: "future"))],"defaultAccountIDs":{"future":"w"}}"#)
        let a = f.store(); try await a.load()
        let work = try await a.create(label: "Work")
        try await a.setDefault(work.id)
        let b = f.store(); try await b.load()
        #expect(await b.defaultAccountIDs == [.claude: work.id, "future": "w"])
    }

    // MARK: setDefault

    @Test func eachProvidersDefaultIsIndependent() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let claude = try await s.create(label: "Work")
        let codex = try await s.create(label: "Personal", provider: Self.codex)
        #expect(try await s.setDefault(claude.id) == claude.id)
        #expect(try await s.setDefault(codex.id, provider: Self.codex) == codex.id)
        #expect(await s.defaultAccountIDs == [.claude: claude.id, Self.codex: codex.id])

        // Clearing one leaves the other, and "default" clears like nil.
        #expect(try await s.setDefault(Account.defaultID, provider: Self.codex) == nil)
        #expect(await s.defaultAccountIDs == [.claude: claude.id])
        #expect(try await s.setDefault(nil) == nil)
        #expect(await s.defaultAccountIDs.isEmpty)
    }

    @Test func aDefaultFromAnotherProviderIsRefusedAndNothingChanges() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let claude = try await s.create(label: "Work")
        let codex = try await s.create(label: "Personal", provider: Self.codex)
        try await s.setDefault(claude.id)
        let revision = await s.listing().revision

        await expectAccountError(.accountUnavailable) { try await s.setDefault(codex.id) }
        await expectAccountError(.accountUnavailable) { try await s.setDefault(claude.id, provider: Self.codex) }
        await expectAccountError(.accountUnavailable) { try await s.setDefault("ghost", provider: Self.codex) }
        #expect(await s.defaultAccountIDs == [.claude: claude.id])
        #expect(await s.listing().revision == revision)
    }

    @Test func settingTheStoredValueAgainKeepsTheRevision() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let codex = try await s.create(label: "Personal", provider: Self.codex)
        try await s.setDefault(codex.id, provider: Self.codex)
        let revision = await s.listing().revision
        try await s.setDefault(codex.id, provider: Self.codex)
        #expect(await s.listing().revision == revision)
    }

    // MARK: remove

    @Test func removingAnAccountClearsOnlyTheEntryThatNamedIt() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let claude = try await s.create(label: "Work")
        let codex = try await s.create(label: "Personal", provider: Self.codex)
        try await s.setDefault(claude.id)
        try await s.setDefault(codex.id, provider: Self.codex)

        try await s.remove(codex.id)
        #expect(await s.defaultAccountIDs == [.claude: claude.id])
        let reloaded = f.store(); try await reloaded.load()
        #expect(await reloaded.defaultAccountIDs == [.claude: claude.id])

        try await s.remove(claude.id)
        #expect(await s.defaultAccountIDs.isEmpty)
    }

    @Test func removingAnAccountWithNoDefaultLeavesTheDefaultsAlone() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let claude = try await s.create(label: "Work")
        let other = try await s.create(label: "Other", provider: Self.codex)
        try await s.setDefault(claude.id)
        try await s.remove(other.id)
        #expect(await s.defaultAccountIDs == [.claude: claude.id])
    }

    // MARK: create and directories

    @Test func createStoresTheProviderAndUsesItsOwnDirectory() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let codex = try await s.create(label: "Personal", provider: Self.codex)
        #expect(codex.provider == "codex")
        let credential = await s.credentialDirectory(codex.id)
        #expect(credential.path == f.root.appending(path: "codex/\(codex.id)").path)
        // CODEX_HOME is the credential directory itself: 0700, no `config/` subdirectory.
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: credential.path, isDirectory: &isDirectory) && isDirectory.boolValue)
        let attributes = try FileManager.default.attributesOfItem(atPath: credential.path)
        #expect((attributes[.posixPermissions] as? Int) == 0o700)
        #expect(!FileManager.default.fileExists(atPath: credential.appending(path: "config").path))
        // Claude's seeding (the shared content's symlinks, `.claude.json`) is Claude-only.
        #expect(!FileManager.default.fileExists(atPath: credential.appending(path: "settings.json").path))
        #expect(!FileManager.default.fileExists(atPath: credential.appending(path: ".claude.json").path))
    }

    @Test func claudesPathIsUnchangedAndTheDefaultProviderIsClaude() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let work = try await s.create(label: "Work")
        #expect(work.provider == "claude")
        #expect(await s.credentialDirectory(work.id).path == f.root.appending(path: "claude/\(work.id)").path)
        #expect(FileManager.default.fileExists(atPath: f.root.appending(path: "claude/\(work.id)/config/settings.json").path))
        // An unknown id falls back to Claude's folder.
        #expect(await s.credentialDirectory("ghost").path == f.root.appending(path: "claude/ghost").path)
    }

    @Test func idsAreOneNamespaceAcrossProviders() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let first = try await s.create(label: "Work")
        let second = try await s.create(label: "work!", provider: Self.codex)
        #expect(first.id == "work")
        #expect(second.id == "work-2")
        try await s.remove(second.id)
        let third = try await s.create(label: "Work?", provider: Self.codex)
        #expect(third.id != second.id && third.id != first.id)
    }

    @Test func aProviderThatIsNotASafeDirectoryNameIsRefused() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        for provider in ["../x", "", "a/b", ".."] {
            await expectAccountError(.invalidRequest) { try await s.create(label: "X", provider: ProviderID(provider)) }
        }
        #expect(await s.list().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: "x").path))
    }

    @Test func ensureConfigDirOnAnUnknownAccountIsRefused() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        await expectAccountError(.accountUnavailable) { try await s.ensureConfigDir("ghost") }
    }
}

/// Hardening of the provider-aware registry (#221 review).
@Suite(.timeLimit(.minutes(1))) struct ProviderAccountStoreHardeningTests {
    private func write(_ f: AccountFixture, _ json: String) throws {
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data(json.utf8).write(to: f.root.appending(path: "accounts.json"))
    }

    private func entry(_ id: String, _ provider: String) -> String {
        #"{"id":"\#(id)","provider":"\#(provider)","label":"\#(id)","createdAt":"2026-01-01T00:00:00Z"}"#
    }

    @Test func anAccountDroppedAtLoadKeepsItsIDRetiredAcrossSaves() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try write(f, #"{"version":1,"accounts":[\#(entry("evil", "../x")),\#(entry("hidden", ".git")),\#(entry("clash", "accounts.json"))]}"#)
        let s = f.store(); try await s.load()
        #expect(await s.list().isEmpty)
        // A save writes the file again; the ids must still be retired afterwards.
        _ = try await s.create(label: "Other")
        let reloaded = f.store(); try await reloaded.load()
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: f.root.appending(path: "accounts.json"))) as? [String: Any])
        #expect(Set(object["retiredIDs"] as? [String] ?? []) == ["evil", "hidden", "clash"])
        // A label whose slug is a dropped id gets a suffix.
        let reused = try await reloaded.create(label: "Evil")
        #expect(reused.id == "evil-2")
    }

    @Test func updateCannotChangeTheProvider() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let work = try await s.create(label: "Work")
        let updated = try await s.update(work.id) { $0.provider = "codex"; $0.label = "Job" }
        #expect(updated.provider == "claude")
        #expect(updated.label == "Job")
        #expect(await s.account(work.id)?.provider == "claude")
    }

    @Test func reservedProviderNamesAreRefused() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        for name in ["accounts.json", "accounts.json.tmp", ".hidden", "."] {
            await expectAccountError(.invalidRequest) { try await s.create(label: "X", provider: ProviderID(name)) }
        }
        #expect(await s.list().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".hidden").path))
    }
}
