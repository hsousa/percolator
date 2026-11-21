import Foundation
import Testing
@testable import PercolatorProtocol

/// #874: `sessions.defaultWorkspace`, the workspace New Session's "Project default" uses.
@Suite(.timeLimit(.minutes(1))) struct DefaultWorkspaceWireTests {
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try PercolatorJSON.decoder().decode(T.self, from: Data(json.utf8))
    }

    @Test func theKeyIsTheDottedConfigKeyAndGitOnly() {
        #expect(ProjectSettingKey.defaultWorkspace.rawValue == "sessions.defaultWorkspace")
        #expect(ProjectSettingKey.defaultWorkspace.isGitOnly)
        #expect(!ProjectSettingKey.defaultWorkspace.isWorktreePoolKey)
        for key in ProjectSettingKey.allCases where key.isWorktreePoolKey { #expect(key.isGitOnly) }
        #expect(!ProjectSettingKey.tint.isGitOnly && !ProjectSettingKey.imageSize.isGitOnly)
    }

    @Test func valuesAreTheConfigWords() {
        #expect(DefaultWorkspace.allCases.map(\.rawValue) == ["worktree", "root"])
        #expect(DefaultWorkspace(rawValue: "root") == .root)
        #expect(DefaultWorkspace(rawValue: "Root") == nil)
    }

    @Test func settingsReadTheEffectiveValue() throws {
        let json = #"{"entries":{"sessions.defaultWorkspace":{"shared":"root","inherited":"worktree"}},"sharedAvailable":true,"localFileTracked":false}"#
        var settings = try decode(ProjectSettings.self, json)
        #expect(settings.defaultWorkspace == .root)
        settings.entries[.defaultWorkspace] = ProjectSettingEntry(user: .string("worktree"), shared: .string("root"))
        #expect(settings.defaultWorkspace == .worktree)
        // An unknown word or kind reads as unknown, never as a choice.
        settings.entries[.defaultWorkspace] = ProjectSettingEntry(user: .string("folder"))
        #expect(settings.defaultWorkspace == nil)
        settings.entries[.defaultWorkspace] = ProjectSettingEntry(user: .bool(true))
        #expect(settings.defaultWorkspace == nil)
        #expect(ProjectSettings().defaultWorkspace == nil)
    }

    @Test func neverInTheFallbackUserSettings() {
        var user = ProjectUserSettings()
        user[.defaultWorkspace] = .string("root")
        #expect(user[.defaultWorkspace] == nil && user.isEmpty)
    }
}
