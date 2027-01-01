import PercolatorProtocol
import Testing

@testable import PercolatorClient

@Suite("SettingScope", .timeLimit(.minutes(1)))
struct SettingScopeTests {
    private func settings(
        _ key: ProjectSettingKey = .model, user: String? = nil, userApplied: Bool = true, shared: String? = nil,
        sharedApplied: Bool = true, inherited: String? = nil, git: Bool = true
    ) -> ProjectSettings {
        ProjectSettings(
            entries: [
                key: ProjectSettingEntry(
                    user: user.map { .string($0) }, userApplied: userApplied, shared: shared.map { .string($0) },
                    sharedApplied: sharedApplied, inherited: inherited.map { .string($0) })
            ], sharedAvailable: git)
    }

    private func scope(_ settings: ProjectSettings?, _ key: ProjectSettingKey = .model) -> SettingScope {
        SettingScope(settings: settings, key: key)
    }

    // MARK: kinds

    @Test func nothingSetIsDefault() {
        #expect(scope(settings()).kind == .default)
        #expect(scope(nil).kind == .default)
        #expect(scope(ProjectSettings()).kind == .default)  // missing key entry
    }

    @Test func inheritedOnlyIsDefault() {
        #expect(scope(settings(inherited: "opus")).kind == .default)
    }

    @Test func userOnlyIsUser() {
        #expect(scope(settings(user: "opus")).kind == .user)
    }

    @Test func sharedOnlyIsShared() {
        let state = scope(settings(shared: "opus"))
        #expect(state.kind == .shared)
        #expect(!state.sharedNeedsTrust)
    }

    @Test func differingUserValueOverridesSharedAndCarriesIt() {
        let state = scope(settings(user: "sonnet", shared: "opus"))
        #expect(state.kind == .override)
        #expect(state.sharedValue == .string("opus"))
    }

    @Test func userEqualToSharedIsSharedNotOverride() {
        #expect(scope(settings(user: "opus", shared: "opus")).kind == .shared)
    }

    @Test func gatedSharedNotAppliedNeedsTrust() {
        let state = scope(settings(shared: "opus", sharedApplied: false))
        #expect(state.kind == .shared)
        #expect(state.sharedNeedsTrust)
        #expect(state.help.lowercased().contains("trust"))
    }

    @Test func userEqualToUnappliedSharedStaysUser() {
        let state = scope(settings(user: "opus", shared: "opus", sharedApplied: false))
        #expect(state.kind == .user)
        #expect(state.sharedNeedsTrust)
    }

    @Test func userOverUnappliedSharedIsOverride() {
        let state = scope(settings(user: "sonnet", shared: "opus", sharedApplied: false))
        #expect(state.kind == .override)
        #expect(state.sharedNeedsTrust)
    }

    @Test func unappliedUserIsNotShownAsApplied() {
        let alone = scope(settings(user: "opus", userApplied: false))
        #expect(alone.kind == .default)
        #expect(alone.userNotApplied)
        #expect(alone.menuActions.contains(.resetToDefault))  // something is still set
        let withShared = scope(settings(user: "opus", userApplied: false, shared: "sonnet"))
        #expect(withShared.kind == .shared)
        #expect(withShared.userNotApplied)
    }

    @Test func columnHiddenWithoutSharedLayer() {
        #expect(!scope(settings(git: false)).showsScopeColumn)
        #expect(scope(settings(git: true)).showsScopeColumn)
        #expect(!scope(nil).showsScopeColumn)
    }

    // MARK: presentation

    @Test func presentationPerKind() {
        let user = scope(settings(user: "a"))
        #expect(user.symbolName == "person.fill")
        #expect(!user.showsOverrideBadge)
        #expect(user.tint == .secondary)
        #expect(user.help == "User · .percolator.local.json")

        let shared = scope(settings(shared: "a"))
        #expect(shared.symbolName == "person.2.fill")
        #expect(shared.tint == .accent)
        #expect(shared.help == "Shared · .percolator.json")

        let override = scope(settings(user: "b", shared: "a"))
        #expect(override.symbolName == "person.fill")
        #expect(override.showsOverrideBadge)
        #expect(override.tint == .orange)
        #expect(override.help == "User override · .percolator.local.json. Shared value: a")

        let unset = scope(settings())
        #expect(unset.symbolName == "circle.dashed")
        #expect(unset.tint == .dimmed)
        #expect(unset.help == "Default")
    }

    @Test func accessibilityLabelsDiffer() {
        let labels = [
            scope(settings(user: "a")), scope(settings(shared: "a")), scope(settings(user: "b", shared: "a")), scope(settings()),
        ].map(\.accessibilityLabel)
        #expect(Set(labels).count == 4)
        #expect(labels.allSatisfy { !$0.isEmpty })
    }

    @Test func accessibilityIDForEveryKey() {
        let expected: [ProjectSettingKey: String] = [
            .tint: "settings-scope-appearance-tint", .icon: "settings-scope-appearance-icon",
            .model: "settings-scope-agent-model", .effort: "settings-scope-agent-effort",
            .permissionMode: "settings-scope-agent-permissionMode", .imageSize: "settings-scope-attachments-imageSize",
            .reuseWorktrees: "settings-scope-worktrees-reuse-enabled", .poolMaxFree: "settings-scope-worktrees-reuse-maxFree",
            .poolIdleDays: "settings-scope-worktrees-reuse-idleDays", .poolWipe: "settings-scope-worktrees-reuse-wipe",
            .defaultWorkspace: "settings-scope-sessions-defaultWorkspace",
            .autoCompactAfter: "settings-scope-agent-autoCompactAfter", .idleCompaction: "settings-scope-agent-idleCompaction",
            .autoResumeOnLimit: "settings-scope-agent-autoResumeOnLimit",
            .muteSimulatorsDuringTests: "settings-scope-simulators-muteDuringTests",
            .issuePrompt: "settings-scope-sessions-issuePrompt", .disposable: "settings-scope-disk-disposable",
            .setupCommand: "settings-scope-worktrees-setup-command", .setupWait: "settings-scope-worktrees-setup-wait",
            .setupCopy: "settings-scope-worktrees-setup-copy", .setupLink: "settings-scope-worktrees-setup-link",
            .teardownCommand: "settings-scope-worktrees-teardown-command",
            .mergeQueueVerify: "settings-scope-mergeQueue-verify", .mergeQueueLanded: "settings-scope-mergeQueue-landed",
            .mergeQueueUpdatesFolder: "settings-scope-mergeQueue-updateProjectFolder",
            .landingMethod: "settings-scope-landing-method", .landingWhen: "settings-scope-landing-when",
        ]
        #expect(expected.count == ProjectSettingKey.allCases.count)
        for key in ProjectSettingKey.allCases {
            #expect(scope(settings(key), key).accessibilityID == expected[key])
        }
    }

    @Test func hostRowIsDimmedAndMenuless() {
        #expect(SettingScope.hostRow.symbolName == "desktopcomputer")
        #expect(SettingScope.hostRow.tint == .dimmed)
        #expect(SettingScope.hostRow.hasMenu == false)
    }

    // MARK: override line / values

    @Test func overrideLineNamesSharedValue() {
        #expect(scope(settings(user: "b", shared: "a")).overrideLine == "Overrides Shared: a")
        #expect(scope(settings(user: "a")).overrideLine == nil)
        #expect(scope(settings(shared: "a")).overrideLine == nil)
    }

    @Test func aStraySharedValueOnANonGitProjectShowsNeitherLineNorTrustNote() {
        let stray = scope(settings(user: "b", shared: "a", sharedApplied: false, git: false))
        #expect(stray.overrideLine == nil)
        #expect(!stray.showsNeedsTrust)
        #expect(scope(settings(user: "b", shared: "a", sharedApplied: false, git: true)).showsNeedsTrust)
    }

    @Test func iconValuesDisplaySymbolNameOrImagePath() {
        #expect(ProjectSettingValue.icon(.symbol("star.fill")).scopeDisplay == "star.fill")
        #expect(ProjectSettingValue.icon(.image("assets/logo.png")).scopeDisplay == "assets/logo.png")
        #expect(ProjectSettingValue.string("#FF0000").scopeDisplay == "#FF0000")
        let entry = ProjectSettingEntry(user: .icon(.symbol("bolt")), shared: .icon(.image("a.png")))
        let state = SettingScope(settings: ProjectSettings(entries: [.icon: entry], sharedAvailable: true), key: .icon)
        #expect(state.kind == .override)
        #expect(state.overrideLine == "Overrides Shared: a.png")
        #expect(state.help.hasSuffix("Shared value: a.png"))
    }

    // MARK: menu

    @Test func menuPerState() {
        #expect(scope(settings(inherited: "x")).menuActions == [.useUser, .useShared])
        #expect(scope(settings(user: "a")).menuActions == [.useUser, .useShared, .resetToDefault])
        #expect(scope(settings(shared: "a")).menuActions == [.useUser, .useShared, .resetToDefault])
        #expect(scope(settings(user: "b", shared: "a")).menuActions == [.shareThisValue, .revertToShared, .resetToDefault])
    }

    @Test func defaultWithoutAnyValueHasNoMenuActions() {
        #expect(scope(settings()).menuActions.isEmpty)
    }

    @Test func resetToDefaultOnlyWhenSomethingIsSet() {
        #expect(!scope(settings(inherited: "x")).menuActions.contains(.resetToDefault))
        #expect(scope(settings(shared: "a", sharedApplied: false)).menuActions.contains(.resetToDefault))
    }

    @Test func nonGitHasNoSharedChoices() {
        #expect(scope(settings(user: "a", git: false)).menuActions == [.useUser, .resetToDefault])
        #expect(scope(settings(inherited: "x", git: false)).menuActions == [.useUser])
        let state = scope(settings(user: "b", shared: "a", git: false))
        #expect(!state.menuActions.contains(.useShared) && !state.menuActions.contains(.shareThisValue))
    }

    @Test func actionTitlesNameTheirFile() {
        #expect(SettingScopeAction.useUser.title == "User · .percolator.local.json")
        #expect(SettingScopeAction.useShared.title == "Shared · .percolator.json")
        #expect(SettingScopeAction.shareThisValue.title == "Share this value")
        #expect(SettingScopeAction.revertToShared.title == "Revert to Shared")
        #expect(SettingScopeAction.resetToDefault.title == "Reset to Default")
    }

    @Test func currentScopeIsMarked() {
        #expect(scope(settings(user: "a")).isCurrent(.useUser))
        #expect(!scope(settings(user: "a")).isCurrent(.useShared))
        #expect(scope(settings(shared: "a")).isCurrent(.useShared))
        #expect(!scope(settings(user: "b", shared: "a")).isCurrent(.useUser))
    }
}

@Suite("SettingScope write mapping", .timeLimit(.minutes(1)))
struct SettingScopeWriteTests {
    private func settings(
        user: String? = nil, shared: String? = nil, sharedApplied: Bool = true, inherited: String? = nil, git: Bool = true
    ) -> ProjectSettings {
        ProjectSettings(
            entries: [
                .model: ProjectSettingEntry(
                    user: user.map { .string($0) }, shared: shared.map { .string($0) }, sharedApplied: sharedApplied,
                    inherited: inherited.map { .string($0) })
            ], sharedAvailable: git)
    }

    private func write(_ action: SettingScopeAction, _ settings: ProjectSettings) -> SettingWrite? {
        SettingScope(settings: settings, key: .model).write(for: action)
    }

    @Test func changeValueSetsUser() {
        let change = SettingWrite.pick(.string("opus"), key: .model, in: settings(user: "sonnet"))
        #expect(change == SettingWrite(key: .model, user: .set(.string("opus")), shared: nil))
    }

    @Test func changeValueOverSharedSetsUserOverride() {
        let change = SettingWrite.pick(.string("opus"), key: .model, in: settings(shared: "sonnet"))
        #expect(change == SettingWrite(key: .model, user: .set(.string("opus")), shared: nil))
    }

    @Test func pickingSharedValueRemovesUser() {
        let change = SettingWrite.pick(.string("opus"), key: .model, in: settings(user: "sonnet", shared: "opus"))
        #expect(change == SettingWrite(key: .model, user: .remove, shared: nil))
    }

    @Test func pickingUnappliedSharedValueStillSetsUser() {
        let change = SettingWrite.pick(.string("opus"), key: .model, in: settings(shared: "opus", sharedApplied: false))
        #expect(change.user == .set(.string("opus")))
    }

    @Test func pickerDefaultRemovesUser() {
        let change = SettingWrite.pick(nil, key: .model, in: settings(user: "a", shared: "b"))
        #expect(change == SettingWrite(key: .model, user: .remove, shared: nil))
    }

    @Test func userToShared() {
        #expect(write(.useShared, settings(user: "a")) == SettingWrite(key: .model, user: .remove, shared: .set(.string("a"))))
    }

    @Test func sharedToUser() {
        #expect(write(.useUser, settings(shared: "a")) == SettingWrite(key: .model, user: .set(.string("a")), shared: .remove))
    }

    @Test func shareThisValueMovesOverrideToShared() {
        #expect(
            write(.shareThisValue, settings(user: "b", shared: "a"))
                == SettingWrite(key: .model, user: .remove, shared: .set(.string("b"))))
    }

    @Test func revertToSharedRemovesUserOnly() {
        #expect(write(.revertToShared, settings(user: "b", shared: "a")) == SettingWrite(key: .model, user: .remove, shared: nil))
    }

    @Test func resetToDefaultRemovesBoth() {
        #expect(write(.resetToDefault, settings(user: "b", shared: "a")) == SettingWrite(key: .model, user: .remove, shared: .remove))
    }

    @Test func resetWithNothingSetIsNil() {
        #expect(write(.resetToDefault, settings()) == nil)
    }

    @Test func scopeChangeFromDefaultUsesInheritedValue() {
        #expect(write(.useUser, settings(inherited: "x")) == SettingWrite(key: .model, user: .set(.string("x")), shared: nil))
        #expect(write(.useShared, settings(inherited: "x")) == SettingWrite(key: .model, user: .remove, shared: .set(.string("x"))))
    }

    @Test func scopeChangeFromDefaultWithNoValueIsNil() {
        #expect(write(.useUser, settings()) == nil)
        #expect(write(.useShared, settings()) == nil)
    }

    @Test func movingToCurrentScopeIsNil() {
        #expect(write(.useUser, settings(user: "a")) == nil)
        #expect(write(.useShared, settings(shared: "a")) == nil)
    }

    @Test func sharedActionsRefusedOnNonGit() {
        #expect(write(.useShared, settings(user: "a", git: false)) == nil)
        #expect(write(.shareThisValue, settings(user: "b", shared: "a", git: false)) == nil)
    }

    @Test func overrideActionsRequireOverride() {
        #expect(write(.revertToShared, settings(user: "a")) == nil)
        #expect(write(.shareThisValue, settings(shared: "a")) == nil)
    }

    @Test func iconValuesMove() {
        let icon = ProjectSettingValue.icon(.symbol("bolt"))
        let all = ProjectSettings(entries: [.icon: ProjectSettingEntry(user: icon)], sharedAvailable: true)
        let result = SettingScope(settings: all, key: .icon).write(for: .useShared)
        #expect(result == SettingWrite(key: .icon, user: .remove, shared: .set(icon)))
    }
}

@Suite("SettingScope edge paths", .timeLimit(.minutes(1)))
struct SettingScopeEdgeTests {
    private func settings(
        _ key: ProjectSettingKey = .model, user: ProjectSettingValue? = nil, userApplied: Bool = true,
        shared: ProjectSettingValue? = nil, sharedApplied: Bool = true, inherited: ProjectSettingValue? = nil, git: Bool = true
    ) -> ProjectSettings {
        ProjectSettings(
            entries: [
                key: ProjectSettingEntry(
                    user: user, userApplied: userApplied, shared: shared, sharedApplied: sharedApplied, inherited: inherited)
            ], sharedAvailable: git)
    }

    private func scope(_ settings: ProjectSettings?, _ key: ProjectSettingKey = .model) -> SettingScope {
        SettingScope(settings: settings, key: key)
    }

    private func str(_ value: String) -> ProjectSettingValue { .string(value) }

    // MARK: Shared not applied (needs trust)

    @Test func unappliedSharedOnlyMenuAndWrites() {
        let state = scope(settings(shared: str("a"), sharedApplied: false))
        #expect(state.menuActions == [.useUser, .useShared, .resetToDefault])
        #expect(state.isCurrent(.useShared))
        #expect(state.write(for: .useShared) == nil)  // already Shared
        #expect(state.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("a")), shared: .remove))
        #expect(state.write(for: .resetToDefault) == SettingWrite(key: .model, user: .remove, shared: .remove))
    }

    @Test func unappliedSharedHelpKeepsKindTextAndAddsTrustNote() {
        let state = scope(settings(shared: str("a"), sharedApplied: false))
        #expect(state.help.hasPrefix("Shared · .percolator.json"))
        #expect(state.help.lowercased().contains("needs trust"))
    }

    @Test func overrideOverUnappliedSharedMenuHelpAndWrites() {
        let state = scope(settings(user: str("b"), shared: str("a"), sharedApplied: false))
        #expect(state.kind == .override)
        #expect(state.menuActions == [.shareThisValue, .revertToShared, .resetToDefault])
        #expect(state.help.hasPrefix("User override · .percolator.local.json. Shared value: a"))
        #expect(state.help.lowercased().contains("needs trust"))
        #expect(state.write(for: .shareThisValue) == SettingWrite(key: .model, user: .remove, shared: .set(str("b"))))
        #expect(state.write(for: .useShared) == SettingWrite(key: .model, user: .remove, shared: .set(str("b"))))
        #expect(state.write(for: .revertToShared) == SettingWrite(key: .model, user: .remove))
    }

    @Test func userEqualToUnappliedSharedUseSharedMovesValueToShared() {
        let state = scope(settings(user: str("a"), shared: str("a"), sharedApplied: false))
        #expect(state.kind == .user)
        #expect(state.isCurrent(.useUser))
        #expect(state.write(for: .useUser) == nil)
        #expect(state.write(for: .useShared) == SettingWrite(key: .model, user: .remove, shared: .set(str("a"))))
    }

    // MARK: User not applied

    @Test func unappliedUserAloneHasNothingToMove() {
        let state = scope(settings(user: str("a"), userApplied: false))
        #expect(state.menuActions == [.resetToDefault])
        #expect(state.write(for: .useUser) == nil)
        #expect(state.write(for: .useShared) == nil)
        #expect(state.write(for: .resetToDefault) == SettingWrite(key: .model, user: .remove, shared: .remove))
    }

    @Test func unappliedUserWithInheritedMovesTheInheritedValue() {
        let state = scope(settings(user: str("a"), userApplied: false, inherited: str("x")))
        #expect(state.menuActions == [.useUser, .useShared, .resetToDefault])
        #expect(state.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("x"))))
        #expect(state.write(for: .useShared) == SettingWrite(key: .model, user: .remove, shared: .set(str("x"))))
    }

    @Test func unappliedUserWithSharedActsAsShared() {
        let all = settings(user: str("a"), userApplied: false, shared: str("b"))
        let state = scope(all)
        #expect(state.kind == .shared)
        #expect(state.menuActions == [.useUser, .useShared, .resetToDefault])
        #expect(state.write(for: .useShared) == nil)
        #expect(state.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("b")), shared: .remove))
        #expect(SettingWrite.pick(str("b"), key: .model, in: all) == SettingWrite(key: .model, user: .remove))
        #expect(SettingWrite.pick(str("a"), key: .model, in: all) == SettingWrite(key: .model, user: .set(str("a"))))
    }

    @Test func pickAgainstUnappliedUserSetsOrRemoves() {
        let all = settings(user: str("a"), userApplied: false)
        #expect(SettingWrite.pick(str("a"), key: .model, in: all) == SettingWrite(key: .model, user: .set(str("a"))))
        #expect(SettingWrite.pick(nil, key: .model, in: all) == SettingWrite(key: .model, user: .remove))
    }

    // MARK: non-git

    @Test func nonGitUseUserFromDefaultWritesUserOnly() {
        let state = scope(settings(inherited: str("x"), git: false))
        #expect(state.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("x")), shared: nil))
        #expect(state.write(for: .useShared) == nil)
    }

    @Test func nonGitStraySharedEntryNeverWritesSharedSide() {
        // The daemon refuses any `shared` change on a non-git project (`invalidRequest`), `.remove` included.
        let stray = scope(settings(shared: str("s"), git: false))
        #expect(stray.menuActions == [.useUser, .resetToDefault])
        #expect(stray.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("s")), shared: nil))
        #expect(stray.write(for: .resetToDefault) == SettingWrite(key: .model, user: .remove, shared: nil))
        let both = scope(settings(user: str("a"), shared: str("s"), git: false))
        #expect(both.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("a"))))
        #expect(both.write(for: .resetToDefault) == SettingWrite(key: .model, user: .remove, shared: nil))
    }

    @Test func nonGitResetIsUserOnly() {
        let state = scope(settings(user: str("a"), git: false))
        #expect(state.write(for: .resetToDefault) == SettingWrite(key: .model, user: .remove, shared: nil))
    }

    // MARK: override actions

    @Test func useUserOnOverrideKeepsUserValueAndDropsShared() {
        let state = scope(settings(user: str("b"), shared: str("a")))
        #expect(state.write(for: .useUser) == SettingWrite(key: .model, user: .set(str("b")), shared: .remove))
    }

    @Test func useSharedOnOverrideEqualsShareThisValue() {
        let state = scope(settings(user: str("b"), shared: str("a")))
        #expect(state.write(for: .useShared) == state.write(for: .shareThisValue))
        #expect(state.write(for: .useShared) == SettingWrite(key: .model, user: .remove, shared: .set(str("b"))))
    }

    // MARK: isCurrent

    @Test func isCurrentForDefaultAndOverrideKinds() {
        for action in SettingScopeAction.allCases {
            #expect(!scope(settings()).isCurrent(action))
            #expect(!scope(settings(user: str("b"), shared: str("a"))).isCurrent(action))
        }
        #expect(!scope(settings(user: str("a"))).isCurrent(.resetToDefault))
    }

    // MARK: pick

    @Test func pickWithNilSettings() {
        #expect(SettingWrite.pick(nil, key: .model, in: nil) == SettingWrite(key: .model, user: .remove))
        #expect(SettingWrite.pick(str("a"), key: .model, in: nil) == SettingWrite(key: .model, user: .set(str("a"))))
    }

    @Test func iconPickAndWrite() {
        let bolt = ProjectSettingValue.icon(.symbol("bolt"))
        let image = ProjectSettingValue.icon(.image("a.png"))
        let all = settings(.icon, user: image, shared: bolt)
        #expect(SettingWrite.pick(bolt, key: .icon, in: all) == SettingWrite(key: .icon, user: .remove))
        let star = ProjectSettingValue.icon(.symbol("star"))
        #expect(SettingWrite.pick(star, key: .icon, in: all) == SettingWrite(key: .icon, user: .set(star)))
        #expect(SettingWrite.pick(nil, key: .icon, in: all) == SettingWrite(key: .icon, user: .remove))
        let state = scope(all, .icon)
        #expect(state.write(for: .shareThisValue) == SettingWrite(key: .icon, user: .remove, shared: .set(image)))
        let sharedImage = scope(settings(.icon, shared: image), .icon)
        #expect(sharedImage.write(for: .useUser) == SettingWrite(key: .icon, user: .set(image), shared: .remove))
    }

    // MARK: other keys

    @Test func otherKeysMapLikeModel() {
        let values: [ProjectSettingKey: (a: ProjectSettingValue, b: ProjectSettingValue)] = [
            .tint: (str("#FF0000"), str("#00FF00")), .icon: (.icon(.symbol("bolt")), .icon(.symbol("star"))),
            .effort: (str("high"), str("low")), .permissionMode: (str("plan"), str("default")),
        ]
        for (key, pair) in values {
            let user = scope(settings(key, user: pair.a), key)
            #expect(user.kind == .user)
            #expect(user.menuActions == [.useUser, .useShared, .resetToDefault])
            #expect(user.write(for: .useShared) == SettingWrite(key: key, user: .remove, shared: .set(pair.a)))
            let shared = scope(settings(key, shared: pair.a), key)
            #expect(shared.kind == .shared)
            #expect(shared.write(for: .useUser) == SettingWrite(key: key, user: .set(pair.a), shared: .remove))
            let all = settings(key, user: pair.b, shared: pair.a)
            let override = scope(all, key)
            #expect(override.kind == .override)
            #expect(override.menuActions == [.shareThisValue, .revertToShared, .resetToDefault])
            #expect(override.write(for: .revertToShared) == SettingWrite(key: key, user: .remove))
            #expect(override.write(for: .shareThisValue) == SettingWrite(key: key, user: .remove, shared: .set(pair.b)))
            #expect(override.write(for: .resetToDefault) == SettingWrite(key: key, user: .remove, shared: .remove))
            #expect(override.overrideLine == "Overrides Shared: \(pair.a.scopeDisplay)")
            #expect(SettingWrite.pick(pair.a, key: key, in: all) == SettingWrite(key: key, user: .remove))
            #expect(SettingWrite.pick(pair.b, key: key, in: settings(key, shared: pair.a)) == SettingWrite(key: key, user: .set(pair.b)))
        }
    }
}
