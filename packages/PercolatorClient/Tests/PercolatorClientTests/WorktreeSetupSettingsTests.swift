import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1375: the Settings page's Worktree Setup rows, as rules.
@Suite(.timeLimit(.minutes(1))) struct WorktreeSetupSettingsTests {
    static func project(_ entries: [ProjectSettingKey: ProjectSettingEntry] = [:], git: Bool = true) -> Project {
        var project = Project(id: WorktreePoolSettingsTests.id, name: "P", path: "/p", isGitRepository: git)
        var all: [ProjectSettingKey: ProjectSettingEntry] = [
            .setupWait: ProjectSettingEntry(inherited: .bool(false)), .setupCopy: ProjectSettingEntry(inherited: .strings([])),
            .setupLink: ProjectSettingEntry(inherited: .strings([])),
        ]
        all.merge(entries) { $1 }
        project.settings = ProjectSettings(entries: all, sharedAvailable: git)
        return project
    }

    @Test func valuesAreTheEffectiveOnesWithEmptyDefaults() {
        let setup = WorktreeSetupSettings(project: Self.project([
            .setupCommand: ProjectSettingEntry(user: .string("npm ci"), shared: .string("make")),
            .setupCopy: ProjectSettingEntry(shared: .strings([".env", "config/*.local"]), inherited: .strings([])),
            .setupWait: ProjectSettingEntry(user: .bool(true), inherited: .bool(false)),
            .teardownCommand: ProjectSettingEntry(shared: .string("make clean")),
        ]))
        #expect(setup.command == "npm ci" && setup.wait && setup.teardownCommand == "make clean")
        #expect(setup.copy == [".env", "config/*.local"] && setup.copyText == ".env, config/*.local")
        #expect(setup.link.isEmpty && setup.linkText.isEmpty)
        // An older daemon without the keys: all empty.
        var bare = Self.project()
        bare.settings = ProjectSettings(sharedAvailable: true)
        let empty = WorktreeSetupSettings(project: bare)
        #expect(empty.command.isEmpty && !empty.wait && empty.copy.isEmpty && empty.teardownCommand.isEmpty)
    }

    @Test func aCommandTheGateWithholdsIsFlagged() {
        let setup = WorktreeSetupSettings(project: Self.project([
            .setupCommand: ProjectSettingEntry(user: .string("make"), userApplied: false),
            .teardownCommand: ProjectSettingEntry(shared: .string("make clean"), sharedApplied: false),
        ]))
        // Shown as written (the person's text), flagged as not running until the project is trusted.
        #expect(setup.command == "make" && setup.teardownCommand == "make clean")
        #expect(setup.isWithheld(.setupCommand) && setup.isWithheld(.teardownCommand))
        #expect(!WorktreeSetupSettings(project: Self.project([.setupCommand: ProjectSettingEntry(user: .string("make"))])).isWithheld(.setupCommand))
        #expect(!WorktreeSetupSettings(project: Self.project()).isWithheld(.setupCommand))
    }

    @Test func listsSplitOnCommasAndNewlinesTrimmedWithoutBlanksOrRepeats() {
        #expect(WorktreeSetupSettings.parseList(" .env ,\n config/*.local,, .env\n ") == [".env", "config/*.local"])
        #expect(WorktreeSetupSettings.parseList("  ").isEmpty)
    }

    @Test func aListCommitSendsTheParsedListOnlyWhenEdited() {
        let setup = WorktreeSetupSettings(project: Self.project())
        #expect(setup.listWrite(" .env ", baseline: "", key: .setupCopy) == SettingWrite(key: .setupCopy, user: .set(.strings([".env"]))))
        #expect(setup.listWrite("node_modules", baseline: "", key: .setupLink)
            == SettingWrite(key: .setupLink, user: .set(.strings(["node_modules"]))))
        // Untouched since seeded: nothing, even when the list changed elsewhere meanwhile.
        #expect(setup.listWrite(".env", baseline: ".env", key: .setupCopy) == nil)
        // Edited to what applies now: nothing.
        #expect(setup.listWrite(" , ", baseline: "x", key: .setupCopy) == nil)
        // Cleared back to the empty default: the User value is removed.
        let set = WorktreeSetupSettings(project: Self.project([.setupCopy: ProjectSettingEntry(user: .strings([".env"]), inherited: .strings([]))]))
        #expect(set.listWrite("", baseline: ".env", key: .setupCopy) == SettingWrite(key: .setupCopy, user: .remove))
    }

    @Test func aCommandCommitSendsTheTextOnlyWhenEdited() {
        let setup = WorktreeSetupSettings(project: Self.project())
        #expect(setup.commandWrite("npm ci\nmake", baseline: "", key: .setupCommand)
            == SettingWrite(key: .setupCommand, user: .set(.string("npm ci\nmake"))))
        #expect(setup.commandWrite("make", baseline: "make", key: .teardownCommand) == nil)
        // Blank with nothing set: nothing to send.
        #expect(setup.commandWrite("  \n", baseline: "x", key: .setupCommand) == nil)
        let set = WorktreeSetupSettings(project: Self.project([.setupCommand: ProjectSettingEntry(user: .string("make"))]))
        // The same text: nothing; blank: the User value is removed.
        #expect(set.commandWrite("make", baseline: "mak", key: .setupCommand) == nil)
        #expect(set.commandWrite(" ", baseline: "make", key: .setupCommand) == SettingWrite(key: .setupCommand, user: .remove))
        #expect(set.commandWrite("make all", baseline: "make", key: .setupCommand)
            == SettingWrite(key: .setupCommand, user: .set(.string("make all"))))
    }

    @Test func theWaitToggleWritesTheUserLayer() {
        let setup = WorktreeSetupSettings(project: Self.project())
        #expect(setup.write(.bool(true), key: .setupWait) == SettingWrite(key: .setupWait, user: .set(.bool(true))))
        #expect(setup.write(.bool(false), key: .setupWait) == nil)
    }

    @Test func onlyGitProjectsOfANewerDaemonShowTheSection() {
        #expect(WorktreeSetupSettings.shows(Self.project()))
        #expect(!WorktreeSetupSettings.shows(Self.project(git: false)))
        // An older daemon publishes no setup entries (it would refuse the keys): no section.
        var older = Self.project()
        older.settings = ProjectSettings(entries: [.poolWipe: ProjectSettingEntry(inherited: .strings([]))], sharedAvailable: true)
        #expect(!WorktreeSetupSettings.shows(older))
    }
}
