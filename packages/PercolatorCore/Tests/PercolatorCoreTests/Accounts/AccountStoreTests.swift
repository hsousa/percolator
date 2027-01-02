import Foundation
import Testing
import PercolatorProtocol
@_spi(Testing) import PercolatorStore
@testable import PercolatorCore

/// A fake shared `~/.claude` and `~/.claude.json` plus an accounts root, all under one temp directory.
struct AccountFixture {
    let base: URL
    var root: URL { base.appending(path: "accounts", directoryHint: .isDirectory) }
    var shared: URL { base.appending(path: "dotclaude", directoryHint: .isDirectory) }
    var sharedJSON: URL { base.appending(path: "dotclaude.json") }
    var sharedCodex: URL { base.appending(path: "dotcodex", directoryHint: .isDirectory) }
    /// The one connection every store of this fixture shares, so a second `store()` sees what a restarted daemon would.
    let database: DaemonDatabase

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "percolator-accounts-\(UUID().uuidString)", directoryHint: .isDirectory)
        database = try testDatabase(in: base)
        let fm = FileManager.default
        try fm.createDirectory(at: shared.appending(path: "projects"), withIntermediateDirectories: true)
        for name in ["settings.json", "CLAUDE.md", ".credentials.json", ".oauth_refresh.lock"] {
            try Data("x".utf8).write(to: shared.appending(path: name))
        }
        try Data(#"{"theme":"dark","oauthAccount":{"emailAddress":"a@b.c"}}"#.utf8).write(to: sharedJSON)
    }

    func store() -> AccountStore {
        AccountStore(root: root, database: database, sharedClaudeDirectory: shared, sharedClaudeJSON: sharedJSON, sharedCodexDirectory: sharedCodex)
    }

    func cleanup() { try? FileManager.default.removeItem(at: base) }
}

@Suite(.timeLimit(.minutes(1))) struct AccountStoreTests {
    @Test func registryRoundTripsAcrossInstances() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let a = f.store()
        await a.load()
        let created = try await a.create(label: "Work")
        let b = f.store()
        await b.load()
        #expect(await b.list().map(\.id) == [created.id])
        #expect(await b.account(created.id)?.label == "Work")
    }

    @Test func aProviderThatCannotNameADirectoryHasNoSystemHome() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        for name in [".hidden", "a/b"] {
            let error = await #expect(throws: ProtocolError.self) { try await s.ensureSystemHome(ProviderID(rawValue: name)) }
            #expect(error?.code == .accountUnavailable, "\(name)")
        }
    }

    @Test func createMakesDirsAndLinksButNeverCredentials() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let config = await s.configDirectory(acc.id)
        #expect(await s.credentialDirectory(acc.id).path == f.root.appending(path: "claude/\(acc.id)").path)
        #expect(config.path == f.root.appending(path: "claude/\(acc.id)/config").path)
        let fm = FileManager.default
        for name in ["settings.json", "CLAUDE.md"] {
            let dest = try fm.destinationOfSymbolicLink(atPath: config.appending(path: name).path)
            #expect(dest == f.shared.appending(path: name).path)
        }
        // ADR 0054: transcripts and the login stay private.
        for name in [".credentials.json", ".oauth_refresh.lock", "projects"] {
            #expect((try? fm.destinationOfSymbolicLink(atPath: config.appending(path: name).path)) == nil)
            #expect(!fm.fileExists(atPath: config.appending(path: name).path))
        }
    }

    /// ADR 0054: only the allowlist is linked; session state (transcripts, todos, history, snapshots) never is.
    @Test func claudeLinksTheWholeAllowlistAndNothingElse() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let fm = FileManager.default
        for name in ["skills", "agents", "commands", "plugins", "hooks", "output-styles", "todos", "shell-snapshots", "file-history"] {
            try fm.createDirectory(at: f.shared.appending(path: name), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: f.shared.appending(path: "history.jsonl"))
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let config = await s.configDirectory(acc.id)
        let shared = ["CLAUDE.md", "agents", "commands", "hooks", "output-styles", "plugins", "settings.json", "skills"]
        #expect(AccountStore.claudeShared.sorted() == shared)
        for name in shared {
            #expect(try fm.destinationOfSymbolicLink(atPath: config.appending(path: name).path) == f.shared.appending(path: name).path, "\(name)")
        }
        #expect(try fm.contentsOfDirectory(atPath: config.path).sorted() == [".claude.json"] + shared)
    }

    /// An account made by an older daemon linked `projects`, `todos`, ... into `~/.claude`: those links go.
    @Test func claudeDropsOlderLinksOffTheAllowlist() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let fm = FileManager.default
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let config = await s.configDirectory(acc.id)
        try fm.createSymbolicLink(at: config.appending(path: "projects"), withDestinationURL: f.shared.appending(path: "projects"))
        try fm.createSymbolicLink(at: config.appending(path: "todos"), withDestinationURL: f.shared.appending(path: "todos"))
        _ = try await s.ensureConfigDir(acc.id)
        for name in ["projects", "todos"] {
            #expect((try? fm.destinationOfSymbolicLink(atPath: config.appending(path: name).path)) == nil, "\(name)")
            #expect(!fm.fileExists(atPath: config.appending(path: name).path), "\(name)")
        }
        #expect(fm.fileExists(atPath: f.shared.appending(path: "projects").path))
    }

    @Test func seededClaudeJSONDropsOauthAccount() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let data = try Data(contentsOf: await s.configDirectory(acc.id).appending(path: ".claude.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["theme"] as? String == "dark")
        #expect(object["oauthAccount"] == nil)
    }

    @Test func seededClaudeJSONIsEmptyWhenSharedUnreadable() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try FileManager.default.removeItem(at: f.sharedJSON)
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let data = try Data(contentsOf: await s.configDirectory(acc.id).appending(path: ".claude.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.isEmpty)
    }

    @Test func ensureRemovesStaleCredentialLinks() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let config = await s.configDirectory(acc.id)
        let fm = FileManager.default
        let link = config.appending(path: ".credentials.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: f.shared.appending(path: ".credentials.json"))
        _ = try await s.ensureConfigDir(acc.id)
        #expect((try? fm.destinationOfSymbolicLink(atPath: link.path)) == nil)
        #expect(!fm.fileExists(atPath: link.path))
    }

    @Test func ensureSkipsExistingEntries() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let acc = try await s.create(label: "Work")
        let file = await s.configDirectory(acc.id).appending(path: "own.txt")
        try Data("mine".utf8).write(to: file)
        try Data("changed".utf8).write(to: f.shared.appending(path: "own.txt"))
        _ = try await s.ensureConfigDir(acc.id)
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine")
    }

    @Test func duplicateLabelThrowsAccountExists() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        _ = try await s.create(label: "Work")
        await #expect(throws: ProtocolError.self) { _ = try await s.create(label: "work") }
        do { _ = try await s.create(label: "WORK") } catch let e as ProtocolError { #expect(e.code == .accountExists) }
    }

    @Test func idSlugsAreUnique() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let a = try await s.create(label: "Work Team")
        let b = try await s.create(label: "Work-Team")
        let c = try await s.create(label: "Work  Team!")
        #expect(a.id == "work-team")
        #expect(b.id == "work-team-2")
        #expect(c.id == "work-team-3")
    }

    @Test func aRemovedAccountsIDIsNeverReused() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let first = try await s.create(label: "Work")
        try await s.remove(first.id)
        let second = try await s.create(label: "Work")
        #expect(first.id == "work")
        #expect(second.id == "work-2")
        try await s.remove(second.id)
        #expect(try await s.create(label: "Work").id == "work-3")
    }

    @Test func retiredIDsPersistAcrossReload() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let first = try await s.create(label: "Work")
        try await s.remove(first.id)
        let s2 = f.store(); await s2.load()
        #expect(await s2.list().isEmpty)
        #expect(try await s2.create(label: "Work").id == "work-2")
    }

    @Test func unsafeIdsAreDroppedOnLoadAndNeverEscapeTheRoot() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let unsafe = ["..", "../evil", "a/b", "/abs/path", ".hidden", "", "x/../../y"]
        for (index, id) in (unsafe + [Account.defaultID, "work"]).enumerated() {
            let json = #"{"id": "\#(id)", "label": "L\#(index)", "needsReauth": false, "createdAt": "2026-01-01T00:00:00Z"}"#
            try seedRow(f.database, .account, id: id, json)
        }
        let s = f.store(); await s.load()
        #expect(await s.list().map(\.id) == ["work"])
        #expect(await s.account(Account.defaultID) == nil)
        let claudeRoot = f.root.appending(path: "claude", directoryHint: .isDirectory).standardizedFileURL.path
        for id in unsafe {
            #expect(await s.account(id) == nil)
            await #expect(throws: ProtocolError.self) { try await s.ensureConfigDir(id) }
            let dir = await s.credentialDirectory(id).standardizedFileURL.path
            #expect(dir.hasPrefix(claudeRoot + "/"), "\(id) maps to \(dir)")
            #expect(dir == claudeRoot + "/invalid-account-id")
        }
        // Nothing was created for them, and the safe one still works.
        #expect(!FileManager.default.fileExists(atPath: f.base.appending(path: "evil").path))
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude/invalid-account-id").path))
        _ = try await s.ensureConfigDir("work")
    }

    @Test func renameChangesLabelAndRejectsDuplicates() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let a = try await s.create(label: "A")
        _ = try await s.create(label: "B")
        let renamed = try await s.rename(a.id, label: "Personal")
        #expect(renamed.label == "Personal")
        #expect(await s.account(a.id)?.label == "Personal")
        do { _ = try await s.rename(a.id, label: "b"); Issue.record("expected throw") } catch let e as ProtocolError { #expect(e.code == .accountExists) }
    }

    @Test func removeDeletesEntryAndDirectory() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let a = try await s.create(label: "A")
        let dir = await s.credentialDirectory(a.id)
        #expect(FileManager.default.fileExists(atPath: dir.path))
        try await s.remove(a.id)
        #expect(await s.account(a.id) == nil)
        #expect(!FileManager.default.fileExists(atPath: dir.path))
        // The shared directory is untouched.
        #expect(FileManager.default.fileExists(atPath: f.shared.appending(path: "settings.json").path))
    }

    @Test func updatePersistsChange() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let a = try await s.create(label: "A")
        let updated = try await s.update(a.id) { $0.needsReauth = true; $0.email = "a@b.c" }
        #expect(updated.needsReauth)
        let s2 = f.store(); await s2.load()
        #expect(await s2.account(a.id)?.email == "a@b.c")
    }

    /// Every mutation bumps the revision handed out with the list, so a publisher can tell a stale list from a newer one.
    @Test func everyMutationBumpsTheListingRevision() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        var last = await s.listing().revision
        func expectBumped(_ step: String) async {
            let now = await s.listing().revision
            #expect(now > last, "\(step) didn't bump the revision")
            last = now
        }
        let a = try await s.create(label: "A")
        await expectBumped("create")
        _ = try await s.rename(a.id, label: "B")
        await expectBumped("rename")
        _ = try await s.update(a.id) { $0.needsReauth = true }
        await expectBumped("update")
        try await s.remove(a.id)
        await expectBumped("remove")
        #expect(await s.listing().accounts.isEmpty)
        // A refused change leaves it alone.
        await #expect(throws: ProtocolError.self) { try await s.rename("missing", label: "C") }
        #expect(await s.listing().revision == last)
    }

    @Test func listExcludesDefault() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        #expect(await s.list().isEmpty)
        #expect(await s.account(Account.defaultID) == nil)
    }

    @Test func longLabelSlugIsCappedAndSurvivesReload() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let a = try await s.create(label: String(repeating: "a", count: 300))
        let b = try await s.create(label: String(repeating: "a", count: 299) + "b")
        #expect(a.id.count <= 64)
        #expect(b.id.count <= 66)
        let s2 = f.store(); await s2.load()
        #expect(await s2.list().map(\.id) == [a.id, b.id])
    }

    @Test func ensureConfigDirRefusesUnknownOrUnsafeIds() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        for id in ["ghost", "../evil", Account.defaultID] {
            do { _ = try await s.ensureConfigDir(id); Issue.record("expected throw for \(id)") } catch let e as ProtocolError { #expect(e.code == .accountUnavailable) }
        }
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude").path))
    }

    @Test func removeKeepsSharedDirectoryContents() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try Data("keep".utf8).write(to: f.shared.appending(path: "projects/file.txt"))
        let s = f.store(); await s.load()
        let a = try await s.create(label: "A")
        try await s.remove(a.id)
        #expect(try String(contentsOf: f.shared.appending(path: "projects/file.txt"), encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: await s.credentialDirectory(a.id).path))
    }

    @Test func removeThrowsAndKeepsAccountWhenDeleteFails() async throws {
        let f = try AccountFixture(); defer { f.cleanup(); chmodAll(f.root, 0o700) }
        let s = f.store(); await s.load()
        let a = try await s.create(label: "A")
        let parent = f.root.appending(path: "claude")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        await #expect(throws: (any Error).self) { try await s.remove(a.id) }
        #expect(await s.account(a.id) != nil)
        let s2 = f.store(); await s2.load()
        #expect(await s2.account(a.id) != nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct AccountListOrderTests {
    @Test func listSortsByLabelIgnoringCase() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        _ = try await s.create(label: "Zed")
        _ = try await s.create(label: "alpha")
        _ = try await s.create(label: "Beta")
        #expect(await s.list().map(\.label) == ["alpha", "Beta", "Zed"])
        #expect(await s.listing().accounts.map(\.label) == ["alpha", "Beta", "Zed"])
    }

    @Test func renameReordersTheList() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let alpha = try await s.create(label: "alpha")
        _ = try await s.create(label: "Beta")
        _ = try await s.rename(alpha.id, label: "Zulu")
        #expect(await s.list().map(\.label) == ["Beta", "Zulu"])
    }

    @Test func removeKeepsTheOrderOfTheRest() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        _ = try await s.create(label: "Zed")
        let beta = try await s.create(label: "Beta")
        _ = try await s.create(label: "alpha")
        try await s.remove(beta.id)
        #expect(await s.list().map(\.label) == ["alpha", "Zed"])
    }

    @Test func restartListsInTheSameOrder() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        _ = try await s.create(label: "Zed")
        _ = try await s.create(label: "alpha")
        let reloaded = f.store(); await reloaded.load()
        #expect(await reloaded.list().map(\.label) == ["alpha", "Zed"])
    }
}

/// The registry's rows in the daemon database (#1003): no database, unreadable or unusable rows, failed saves.
@Suite(.timeLimit(.minutes(1))) struct AccountStoreDatabaseTests {
    /// A directory an earlier registry left behind, holding a login.
    private func leftover(_ f: AccountFixture, _ id: String) throws -> URL {
        let directory = f.root.appending(path: "claude/\(id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appending(path: "login")
        try Data("keep".utf8).write(to: file)
        return file
    }

    @Test func withoutADatabaseCreateIsRefusedAndAnExistingDirectorySurvives() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let file = try leftover(f, "work")
        let s = AccountStore(
            root: f.root, database: nil, sharedClaudeDirectory: f.shared, sharedClaudeJSON: f.sharedJSON, sharedCodexDirectory: f.sharedCodex
        )
        await s.load()
        #expect(await s.list().isEmpty)
        await #expect(throws: ProtocolError.databaseUnavailable) { try await s.create(label: "Work") }
        #expect(await s.list().isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude/work/config").path))
    }

    @Test func aFailedLoadLeavesTheRegistryEmptyAndNothingIsWrittenOrDeleted() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let file = try leftover(f, "work")
        try seedRow(f.database, .retiredAccount, id: "old", "true")
        try seedRow(f.database, .accountDefault, id: "claude", #""work""#)
        try f.database.dropTable(.account)
        let s = f.store(); await s.load()
        #expect(await s.list().isEmpty)
        #expect(await s.defaultAccountIDs.isEmpty)
        await #expect(throws: ProtocolError.databaseUnavailable) { try await s.create(label: "Work") }
        await #expect(throws: ProtocolError.self) { try await s.ensureConfigDir("work") }
        #expect(try storedRows(f.database, .retiredAccount) == ["old": "true"])
        #expect(try storedRows(f.database, .accountDefault) == ["claude": #""work""#])
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude/work/config").path))
    }

    /// A login lost with an old database is never taken over by a new account of the same name, whatever its provider.
    @Test func aNewAccountNeverTakesALeftoverDirectory() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let file = try leftover(f, "work")
        try FileManager.default.createDirectory(at: f.root.appending(path: "codex/home"), withIntermediateDirectories: true)
        let s = f.store(); await s.load()
        let work = try await s.create(label: "Work")
        #expect(work.id == "work-2")
        #expect(try await s.create(label: "Home").id == "home-2")
        try await s.remove(work.id)
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
    }

    @Test func aCreateThatCantSaveKeepsAnExistingDirectoryAndRemovesTheOneItMade() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let file = try leftover(f, "work")
        let s = f.store(); await s.load()
        try f.database.blockWrites(to: .account)
        await #expect(throws: (any Error).self) { try await s.create(label: "Work") }
        await #expect(throws: (any Error).self) { try await s.create(label: "Home") }
        #expect(await s.list().isEmpty)
        #expect(try String(contentsOf: file, encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude/home").path))
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude/work-2").path))
        #expect(try storedRows(f.database, .account).isEmpty)
    }

    @Test func unusableRowsAreDroppedAndTheirIDsStayRetiredAcrossReload() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        func json(_ id: String) -> String { #"{"id": "\#(id)", "label": "\#(id)", "needsReauth": false, "createdAt": "2026-01-01T00:00:00Z"}"# }
        try seedRow(f.database, .account, id: "broken", "garbage")
        try seedRow(f.database, .account, id: "alias", json("other"))
        try seedRow(f.database, .account, id: "ok", json("ok"))
        let s = f.store(); await s.load()
        #expect(await s.list().map(\.id) == ["ok"])
        #expect(await s.account("other") == nil)
        // A save drops the rows; the ids must still be retired afterwards.
        _ = try await s.create(label: "Home")
        #expect(try Set(storedRows(f.database, .account).keys) == ["ok", "home"])
        #expect(try Set(storedRows(f.database, .retiredAccount).keys) == ["broken", "alias"])
        let reloaded = f.store(); await reloaded.load()
        #expect(try await reloaded.create(label: "Broken").id == "broken-2")
        #expect(try await reloaded.create(label: "Alias").id == "alias-2")
    }

    /// #1728: every account's own, System's, and the person's only when asked for.
    @Test func conversationHomesCoverEveryAccount() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let work = try await s.create(label: "Work"), side = try await s.create(label: "Side", provider: .codex)
        let own = [("claude", "default/config"), ("codex", "default"), ("claude", "\(work.id)/config"), ("codex", side.id)].map {
            "\($0.0) \(f.root.path)/\($0.0)/\($0.1)"
        }
        func homes(_ includesPersons: Bool) async -> [String] {
            await s.conversationHomes(includesPersons: includesPersons).map { "\($0.provider) \($0.directory.path)" }
        }
        #expect(await homes(false) == own)
        #expect(await homes(true) == ["claude \(f.shared.path)", "codex \(f.sharedCodex.path)"] + own)

        try ConversationStores.claude(f.shared, id: "a", folder: "/h/app")
        try ConversationStores.claude(await s.configDirectory(work.id), id: "b", folder: "/h/app")
        try ConversationStores.rollout(f.sharedCodex, id: "c", folder: "/h/app")
        let all = await Daemon.conversationReader(accounts: s, providers: .default, includesPersons: true)()({ _ in true })
        #expect(all.mapValues { Set($0.map(\.id)) } == [.claude: ["a", "b"], .codex: ["c"]])
        let owned = await Daemon.conversationReader(accounts: s, providers: .default, includesPersons: false)()({ _ in true })
        #expect(owned.mapValues { Set($0.map(\.id)) } == [.claude: ["b"], .codex: []])
    }

    @Test func aSaveThatFailsPartwayChangesNothing() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let work = try await s.create(label: "Work")
        try await s.setDefault(work.id)
        let accounts = try storedRows(f.database, .account)
        let revision = await s.listing().revision
        // Removing the default account rewrites the account rows first, then fails on the default's.
        try f.database.blockWrites(to: .accountDefault)
        await #expect(throws: (any Error).self) { try await s.remove(work.id) }
        #expect(try storedRows(f.database, .account) == accounts)
        #expect(try storedRows(f.database, .retiredAccount).isEmpty)
        #expect(try storedRows(f.database, .accountDefault).keys.sorted() == ["claude"])
        #expect(await s.list().map(\.id) == [work.id])
        #expect(await s.defaultAccountIDs == [.claude: work.id])
        #expect(await s.listing().revision == revision)
    }
}

private func chmodAll(_ url: URL, _ mode: Int) {
    try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.appending(path: "claude").path)
}
