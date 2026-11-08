import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// A fake shared `~/.claude` and `~/.claude.json` plus an accounts root, all under one temp directory.
struct AccountFixture {
    let base: URL
    var root: URL { base.appending(path: "accounts", directoryHint: .isDirectory) }
    var shared: URL { base.appending(path: "dotclaude", directoryHint: .isDirectory) }
    var sharedJSON: URL { base.appending(path: "dotclaude.json") }
    var sharedCodex: URL { base.appending(path: "dotcodex", directoryHint: .isDirectory) }

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "percolator-accounts-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fm = FileManager.default
        try fm.createDirectory(at: shared.appending(path: "projects"), withIntermediateDirectories: true)
        for name in ["settings.json", "CLAUDE.md", ".credentials.json", ".oauth_refresh.lock"] {
            try Data("x".utf8).write(to: shared.appending(path: name))
        }
        try Data(#"{"theme":"dark","oauthAccount":{"emailAddress":"a@b.c"}}"#.utf8).write(to: sharedJSON)
    }

    func store() -> AccountStore {
        AccountStore(root: root, sharedClaudeDirectory: shared, sharedClaudeJSON: sharedJSON, sharedCodexDirectory: sharedCodex)
    }

    func cleanup() { try? FileManager.default.removeItem(at: base) }
}

@Suite(.timeLimit(.minutes(1))) struct AccountStoreTests {
    @Test func registryRoundTripsAcrossInstances() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let a = f.store()
        try await a.load()
        let created = try await a.create(label: "Work")
        let b = f.store()
        try await b.load()
        #expect(await b.list().map(\.id) == [created.id])
        #expect(await b.account(created.id)?.label == "Work")
    }

    @Test func createMakesDirsAndLinksButNeverCredentials() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let acc = try await s.create(label: "Work")
        let config = await s.configDirectory(acc.id)
        #expect(await s.credentialDirectory(acc.id).path == f.root.appending(path: "claude/\(acc.id)").path)
        #expect(config.path == f.root.appending(path: "claude/\(acc.id)/config").path)
        let fm = FileManager.default
        for name in ["settings.json", "CLAUDE.md", "projects"] {
            let dest = try fm.destinationOfSymbolicLink(atPath: config.appending(path: name).path)
            #expect(dest == f.shared.appending(path: name).path)
        }
        for name in [".credentials.json", ".oauth_refresh.lock"] {
            #expect((try? fm.destinationOfSymbolicLink(atPath: config.appending(path: name).path)) == nil)
            #expect(!fm.fileExists(atPath: config.appending(path: name).path))
        }
    }

    @Test func seededClaudeJSONDropsOauthAccount() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let acc = try await s.create(label: "Work")
        let data = try Data(contentsOf: await s.configDirectory(acc.id).appending(path: ".claude.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["theme"] as? String == "dark")
        #expect(object["oauthAccount"] == nil)
    }

    @Test func seededClaudeJSONIsEmptyWhenSharedUnreadable() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try FileManager.default.removeItem(at: f.sharedJSON)
        let s = f.store(); try await s.load()
        let acc = try await s.create(label: "Work")
        let data = try Data(contentsOf: await s.configDirectory(acc.id).appending(path: ".claude.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object.isEmpty)
    }

    @Test func ensureRemovesStaleCredentialLinks() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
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
        let s = f.store(); try await s.load()
        let acc = try await s.create(label: "Work")
        let file = await s.configDirectory(acc.id).appending(path: "own.txt")
        try Data("mine".utf8).write(to: file)
        try Data("changed".utf8).write(to: f.shared.appending(path: "own.txt"))
        _ = try await s.ensureConfigDir(acc.id)
        #expect(try String(contentsOf: file, encoding: .utf8) == "mine")
    }

    @Test func duplicateLabelThrowsAccountExists() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        _ = try await s.create(label: "Work")
        await #expect(throws: ProtocolError.self) { _ = try await s.create(label: "work") }
        do { _ = try await s.create(label: "WORK") } catch let e as ProtocolError { #expect(e.code == .accountExists) }
    }

    @Test func idSlugsAreUnique() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let a = try await s.create(label: "Work Team")
        let b = try await s.create(label: "Work-Team")
        let c = try await s.create(label: "Work  Team!")
        #expect(a.id == "work-team")
        #expect(b.id == "work-team-2")
        #expect(c.id == "work-team-3")
    }

    @Test func aRemovedAccountsIDIsNeverReused() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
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
        let s = f.store(); try await s.load()
        let first = try await s.create(label: "Work")
        try await s.remove(first.id)
        let s2 = f.store(); try await s2.load()
        #expect(await s2.list().isEmpty)
        #expect(try await s2.create(label: "Work").id == "work-2")
    }

    @Test func aRegistryWithoutRetiredIDsStillLoads() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        let json = #"""
        {"version": 1, "accounts": [{"id": "work", "label": "Work", "needsReauth": false, "createdAt": "2026-01-01T00:00:00Z"}]}
        """#
        try Data(json.utf8).write(to: f.root.appending(path: "accounts.json"))
        let s = f.store(); try await s.load()
        #expect(await s.list().map(\.id) == ["work"])
        #expect(try await s.create(label: "Home").id == "home")
    }

    @Test func aRegistryFromANewerVersionLoadsEmpty() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        let json = #"""
        {"version": 99, "accounts": [{"id": "work", "label": "Work", "needsReauth": false, "createdAt": "2026-01-01T00:00:00Z"}], "retiredIDs": ["old"]}
        """#
        let file = f.root.appending(path: "accounts.json")
        try Data(json.utf8).write(to: file)
        let s = f.store(); try await s.load()
        #expect(await s.list().isEmpty)
        #expect(await s.account("work") == nil)
        // Loading alone never rewrites the newer file.
        #expect(try Data(contentsOf: file) == Data(json.utf8))
        await #expect(throws: ProtocolError.self) { try await s.ensureConfigDir("work") }
    }

    @Test func unsafeIdsAreDroppedOnLoadAndNeverEscapeTheRoot() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        let unsafe = ["..", "../evil", "a/b", "/abs/path", ".hidden", "", "x/../../y"]
        let entries = (unsafe + [Account.defaultID, "work"]).enumerated().map { index, id in
            #"{"id": "\#(id)", "label": "L\#(index)", "needsReauth": false, "createdAt": "2026-01-01T00:00:00Z"}"#
        }
        let json = #"{"version": 1, "accounts": [\#(entries.joined(separator: ","))]}"#
        try Data(json.utf8).write(to: f.root.appending(path: "accounts.json"))
        let s = f.store(); try await s.load()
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
        let s = f.store(); try await s.load()
        let a = try await s.create(label: "A")
        _ = try await s.create(label: "B")
        let renamed = try await s.rename(a.id, label: "Personal")
        #expect(renamed.label == "Personal")
        #expect(await s.account(a.id)?.label == "Personal")
        do { _ = try await s.rename(a.id, label: "b"); Issue.record("expected throw") } catch let e as ProtocolError { #expect(e.code == .accountExists) }
    }

    @Test func removeDeletesEntryAndDirectory() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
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
        let s = f.store(); try await s.load()
        let a = try await s.create(label: "A")
        let updated = try await s.update(a.id) { $0.needsReauth = true; $0.email = "a@b.c" }
        #expect(updated.needsReauth)
        let s2 = f.store(); try await s2.load()
        #expect(await s2.account(a.id)?.email == "a@b.c")
    }

    /// Every mutation bumps the revision handed out with the list, so a publisher can tell a stale list from a newer one.
    @Test func everyMutationBumpsTheListingRevision() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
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
        let s = f.store(); try await s.load()
        #expect(await s.list().isEmpty)
        #expect(await s.account(Account.defaultID) == nil)
    }

    @Test func unreadableRegistryLoadsEmpty() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: f.root.appending(path: "accounts.json"))
        let s = f.store()
        try await s.load()
        #expect(await s.list().isEmpty)
    }

    @Test func longLabelSlugIsCappedAndSurvivesReload() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let a = try await s.create(label: String(repeating: "a", count: 300))
        let b = try await s.create(label: String(repeating: "a", count: 299) + "b")
        #expect(a.id.count <= 64)
        #expect(b.id.count <= 66)
        let s2 = f.store(); try await s2.load()
        #expect(await s2.list().map(\.id) == [a.id, b.id])
    }

    @Test func ensureConfigDirRefusesUnknownOrUnsafeIds() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        for id in ["ghost", "../evil", Account.defaultID] {
            do { _ = try await s.ensureConfigDir(id); Issue.record("expected throw for \(id)") } catch let e as ProtocolError { #expect(e.code == .accountUnavailable) }
        }
        #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "claude").path))
    }

    @Test func removeKeepsSharedDirectoryContents() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        try Data("keep".utf8).write(to: f.shared.appending(path: "projects/file.txt"))
        let s = f.store(); try await s.load()
        let a = try await s.create(label: "A")
        try await s.remove(a.id)
        #expect(try String(contentsOf: f.shared.appending(path: "projects/file.txt"), encoding: .utf8) == "keep")
        #expect(!FileManager.default.fileExists(atPath: await s.credentialDirectory(a.id).path))
    }

    @Test func removeThrowsAndKeepsAccountWhenDeleteFails() async throws {
        let f = try AccountFixture(); defer { f.cleanup(); chmodAll(f.root, 0o700) }
        let s = f.store(); try await s.load()
        let a = try await s.create(label: "A")
        let parent = f.root.appending(path: "claude")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }
        await #expect(throws: (any Error).self) { try await s.remove(a.id) }
        #expect(await s.account(a.id) != nil)
        let s2 = f.store(); try await s2.load()
        #expect(await s2.account(a.id) != nil)
    }
}

@Suite(.timeLimit(.minutes(1))) struct AccountListOrderTests {
    @Test func listSortsByLabelIgnoringCase() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        _ = try await s.create(label: "Zed")
        _ = try await s.create(label: "alpha")
        _ = try await s.create(label: "Beta")
        #expect(await s.list().map(\.label) == ["alpha", "Beta", "Zed"])
        #expect(await s.listing().accounts.map(\.label) == ["alpha", "Beta", "Zed"])
    }

    @Test func renameReordersTheList() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let alpha = try await s.create(label: "alpha")
        _ = try await s.create(label: "Beta")
        _ = try await s.rename(alpha.id, label: "Zulu")
        #expect(await s.list().map(\.label) == ["Beta", "Zulu"])
    }

    @Test func removeKeepsTheOrderOfTheRest() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        _ = try await s.create(label: "Zed")
        let beta = try await s.create(label: "Beta")
        _ = try await s.create(label: "alpha")
        try await s.remove(beta.id)
        #expect(await s.list().map(\.label) == ["alpha", "Zed"])
    }

    @Test func restartListsInTheSameOrder() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        _ = try await s.create(label: "Zed")
        _ = try await s.create(label: "alpha")
        let reloaded = f.store(); try await reloaded.load()
        #expect(await reloaded.list().map(\.label) == ["alpha", "Zed"])
    }
}

private func chmodAll(_ url: URL, _ mode: Int) {
    try? FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.appending(path: "claude").path)
}
