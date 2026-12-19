import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AccountEnvironmentTests {
    /// ADR 0054: nil and System name the Percolator-owned System home, laid out like a stored account's.
    @Test func overlayForNilAndSystemIsTheSystemHome() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let expected = [
            AccountEnvironment.credentialVariable: f.root.appending(path: "claude/default").path,
            AccountEnvironment.configVariable: f.root.appending(path: "claude/default/config").path,
        ]
        #expect(try await AccountEnvironment.overlay(for: nil, store: s) == expected)
        #expect(try await AccountEnvironment.overlay(for: Account.defaultID, store: s) == expected)
        let fm = FileManager.default
        #expect(try fm.destinationOfSymbolicLink(atPath: f.root.appending(path: "claude/default/config/settings.json").path) == f.shared.appending(path: "settings.json").path)
        #expect(!fm.fileExists(atPath: f.root.appending(path: "claude/default/config/projects").path))
        let data = try Data(contentsOf: f.root.appending(path: "claude/default/config/.claude.json"))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(object["oauthAccount"] == nil, "System signs in on its own")
    }

    /// A System home that can't be laid out (a file where the provider folder belongs) is `accountUnavailable`.
    @Test func aSystemHomeThatCannotBePreparedIsUnavailable() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        try FileManager.default.createDirectory(at: f.root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: f.root.appending(path: "claude"))
        let error = await #expect(throws: ProtocolError.self) { try await AccountEnvironment.overlay(for: nil, store: s) }
        #expect(error?.code == .accountUnavailable)
    }

    @Test func overlayForKnownAccountSetsBothVariables() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        let a = try await s.create(label: "Work")
        let overlay = try await AccountEnvironment.overlay(for: a.id, store: s)
        #expect(overlay[AccountEnvironment.credentialVariable] == f.root.appending(path: "claude/\(a.id)").path)
        #expect(overlay[AccountEnvironment.configVariable] == f.root.appending(path: "claude/\(a.id)/config").path)
        #expect(overlay.count == 2)
    }

    @Test func overlayForUnknownAccountThrows() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); await s.load()
        do { _ = try await AccountEnvironment.overlay(for: "nope", store: s); Issue.record("expected throw") } catch let e as ProtocolError {
            #expect(e.code == .accountUnavailable)
        }
    }

    @Test func clearingInheritedDropsOnlyValuesUnderAccountsRoot() {
        let root = URL(fileURLWithPath: "/tmp/p/accounts", isDirectory: true)
        let env = [
            "CLAUDE_SECURESTORAGE_CONFIG_DIR": "/tmp/p/accounts/claude/work",
            "CLAUDE_CONFIG_DIR": "/Users/me/other",
            "PATH": "/usr/bin",
        ]
        let cleared = AccountEnvironment.clearingInherited(env, accountsRoot: root)
        #expect(cleared["CLAUDE_SECURESTORAGE_CONFIG_DIR"] == nil)
        #expect(cleared["CLAUDE_CONFIG_DIR"] == "/Users/me/other")
        #expect(cleared["PATH"] == "/usr/bin")
        let both = AccountEnvironment.clearingInherited(
            ["CLAUDE_CONFIG_DIR": "/tmp/p/accounts/claude/w/config", "X": "1"], accountsRoot: root)
        #expect(both == ["X": "1"])
        // A sibling that merely shares the prefix is not under the root.
        let sibling = AccountEnvironment.clearingInherited(["CLAUDE_CONFIG_DIR": "/tmp/p/accounts-old/x"], accountsRoot: root)
        #expect(sibling["CLAUDE_CONFIG_DIR"] != nil)
    }
}
