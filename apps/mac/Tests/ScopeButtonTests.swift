import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

@Suite(.timeLimit(.minutes(1))) struct ScopeButtonTests {
    private static func settings(_ entry: ProjectSettingEntry, key: ProjectSettingKey = .model, git: Bool = true) -> ProjectSettings {
        ProjectSettings(entries: [key: entry], sharedAvailable: git)
    }

    @Test func tintRolesMapToTheirColours() {
        #expect(SettingScope.Tint.secondary.color == .secondary)
        #expect(SettingScope.Tint.accent.color == .accentColor)
        #expect(SettingScope.Tint.orange.color == .statusWaiting)
        #expect(SettingScope.Tint.dimmed.color == Color.secondary.opacity(0.45))
        #expect(SettingScope.hostRow.tint.color == SettingScope.Tint.dimmed.color)
    }

    @Test func accessibilityValueNamesTheScope() {
        #expect(SettingScope(settings: Self.settings(ProjectSettingEntry()), key: .model).accessibilityValue == "default")
        #expect(SettingScope(settings: Self.settings(ProjectSettingEntry(user: .string("opus"))), key: .model).accessibilityValue == "user")
        #expect(SettingScope(settings: Self.settings(ProjectSettingEntry(shared: .string("opus"))), key: .model).accessibilityValue == "shared")
        let override = Self.settings(ProjectSettingEntry(user: .string("haiku"), shared: .string("opus")))
        #expect(SettingScope(settings: override, key: .model).accessibilityValue == "override")
    }

    @Test func menuItemAndLineIDsAreUniquePerKey() {
        let scope = SettingScope(settings: Self.settings(ProjectSettingEntry(user: .string("#112233")), key: .tint), key: .tint)
        let ids = SettingScopeAction.allCases.map { $0.accessibilityID(in: scope) }
        #expect(ids == [
            "settings-scope-appearance-tint-user", "settings-scope-appearance-tint-shared", "settings-scope-appearance-tint-share",
            "settings-scope-appearance-tint-revert", "settings-scope-appearance-tint-reset",
        ])
        #expect(scope.lineActionID(.shareThisValue) == "settings-scope-share-appearance-tint")
        #expect(scope.lineActionID(.revertToShared) == "settings-scope-revert-appearance-tint")
        let mode = SettingScope(settings: nil, key: .permissionMode)
        #expect(mode.lineActionID(.revertToShared) == "settings-scope-revert-agent-permissionMode")
    }
}
