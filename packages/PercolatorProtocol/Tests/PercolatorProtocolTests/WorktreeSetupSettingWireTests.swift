import Foundation
import Testing
@testable import PercolatorProtocol

/// 195 (#1375): worktree setup and teardown as project settings.
@Suite(.timeLimit(.minutes(1))) struct WorktreeSetupSettingWireTests {
    private static let keys: [ProjectSettingKey] = [.setupCommand, .setupWait, .setupCopy, .setupLink, .teardownCommand]

    @Test func rawValuesArePinned() {
        #expect(Self.keys.map(\.rawValue) == [
            "worktrees.setup.command", "worktrees.setup.wait", "worktrees.setup.copy", "worktrees.setup.link", "worktrees.teardown.command",
        ])
    }

    @Test func keyClassification() {
        for key in Self.keys {
            #expect(key.isWorktreeSetupKey && key.isGitOnly && !key.isWorktreePoolKey)
        }
        #expect(ProjectSettingKey.setupCommand.isCommand && ProjectSettingKey.teardownCommand.isCommand)
        #expect(!ProjectSettingKey.setupWait.isCommand && !ProjectSettingKey.setupCopy.isCommand && !ProjectSettingKey.setupLink.isCommand)
        #expect(!ProjectSettingKey.autoResumeOnLimit.isWorktreeSetupKey && !ProjectSettingKey.poolWipe.isWorktreeSetupKey)
        #expect(ProjectSettingKey.allCases.filter(\.isWorktreeSetupKey) == Self.keys)
    }

    @Test func settingsGoldenRoundTrips() throws {
        let settings = ProjectSettings(
            entries: [
                .setupCommand: ProjectSettingEntry(shared: .string("make setup")),
                .setupWait: ProjectSettingEntry(user: .bool(false)),
                .setupCopy: ProjectSettingEntry(shared: .strings([".env", "config/local.json"])),
            ],
            sharedAvailable: true)
        let raw = String(decoding: try PercolatorJSON.encoder().encode(settings), as: UTF8.self)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        let entries = try #require(object["entries"] as? [String: [String: Any]])
        #expect(entries.keys.sorted() == ["worktrees.setup.command", "worktrees.setup.copy", "worktrees.setup.wait"])
        #expect(entries["worktrees.setup.command"]?["shared"] as? String == "make setup")
        #expect(entries["worktrees.setup.wait"]?["user"] as? Bool == false)
        #expect(entries["worktrees.setup.copy"]?["shared"] as? [String] == [".env", "config/local.json"])
        #expect(try PercolatorJSON.decoder().decode(ProjectSettings.self, from: Data(raw.utf8)) == settings)
    }

    @Test func updateParamsRoundTripForEveryKey() throws {
        for key in Self.keys {
            let params = UpdateProjectSettingParams(projectID: ProjectID(host: HostID(rawValue: "h"), local: "p"), key: key, user: .remove, shared: .set(.strings(["a"])))
            let request = Request.projectUpdateSetting(params)
            let data = try PercolatorJSON.encoder().encode(Envelope.request(id: 1, request))
            #expect(try PercolatorJSON.decoder().decode(Envelope.self, from: data) == .request(id: 1, request))
        }
    }

    @Test func userSettingsIgnoreTheKeys() {
        var user = ProjectUserSettings()
        for key in Self.keys {
            user[key] = .string("x")
            #expect(user[key] == nil)
        }
        user[.setupWait] = .bool(true)
        user[.setupCopy] = .strings(["a"])
        #expect(user.isEmpty)
    }
}
