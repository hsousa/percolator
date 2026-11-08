import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct AccountEnvironmentTests {
    @Test func overlayIsEmptyForNilAndDefault() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        #expect(try await AccountEnvironment.overlay(for: nil, store: s) == [:])
        #expect(try await AccountEnvironment.overlay(for: Account.defaultID, store: s) == [:])
    }

    @Test func overlayForKnownAccountSetsBothVariables() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
        let a = try await s.create(label: "Work")
        let overlay = try await AccountEnvironment.overlay(for: a.id, store: s)
        #expect(overlay[AccountEnvironment.credentialVariable] == f.root.appending(path: "claude/\(a.id)").path)
        #expect(overlay[AccountEnvironment.configVariable] == f.root.appending(path: "claude/\(a.id)/config").path)
        #expect(overlay.count == 2)
    }

    @Test func overlayForUnknownAccountThrows() async throws {
        let f = try AccountFixture(); defer { f.cleanup() }
        let s = f.store(); try await s.load()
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
