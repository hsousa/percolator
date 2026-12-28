import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import PercolatorCompanion

/// The iOS palette's glue (#1082): what the host can do, which commands it runs, New Window's activity.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteGlueTests {
    /// New Session (#1083), Rename and Add Project (#1084) pages on both; New Window only on an iPad; never Finder.
    @Test func onlyAnIPadOpensNewWindowsAndNothingRevealsInFinder() {
        #expect(IOSPaletteActions.capabilities(multipleScenes: true) == [.newWindow, .newSession, .renameSession, .addProject, .agents])
        #expect(IOSPaletteActions.capabilities(multipleScenes: false) == [.newSession, .renameSession, .addProject, .agents])
    }

    @Test func iOSRunsOnlyTheCommandsItHasAndTheRestAreUnsupported() throws {
        let phone = IOSCommandTarget.context(hasSession: true, canRenameSession: true, canOpenTasks: true, multipleScenes: false)
        let registry = AppCommandRegistry.builtIn
        let available = Set(registry.commands.filter { $0.isAvailable(in: phone) }.map(\.id))
        #expect(available == ["add-host", "command-palette", "new-session", "new-terminal", "show-diff", "show-files", "rename-session",
                              "new-simulator-tab", "new-browser-tab", "show-tasks", "open-tab"])
        let pad = IOSCommandTarget.context(hasSession: true, multipleScenes: true)
        #expect(try #require(registry.command("new-window")).isAvailable(in: pad))
        // #926: Show Tasks runs on iOS, enabled while the shown session has an agent whose provider has background tasks.
        let showTasks = try #require(registry.command("show-tasks"))
        #expect(!showTasks.isAvailable(in: pad))
        #expect(showTasks.isAvailable(in: IOSCommandTarget.context(hasSession: true, canOpenTasks: true, multipleScenes: false)))
        // #1173: Go to Line (⌘L) runs while the shown session has an editor; find stays the text view's own.
        let goToLine = try #require(registry.command("go-to-line"))
        #expect(!goToLine.isAvailable(in: phone))
        let editing = IOSCommandTarget.context(hasSession: true, editorFocused: true, multipleScenes: false)
        #expect(goToLine.isAvailable(in: editing))
        #expect(!(try #require(registry.command("find")).isAvailable(in: editing)))
        // #1647: page notes, while a browser tab that can have them is in front.
        let notes = try #require(registry.command("toggle-page-notes"))
        #expect(!notes.isAvailable(in: phone))
        #expect(notes.isAvailable(in: IOSCommandTarget.context(hasSession: true, pageNotes: .open(.page), multipleScenes: false)))
        #expect(!notes.isAvailable(in: IOSCommandTarget.context(hasSession: true, pageNotes: .unavailable(.simulator), multipleScenes: false)))
        let noSession = IOSCommandTarget.context(hasSession: false, multipleScenes: false)
        #expect(!(try #require(registry.command("new-terminal")).isAvailable(in: noSession)), "the command's own rule still applies")
        #expect(!(try #require(registry.command("rename-session")).isAvailable(in: noSession)), "nothing to rename")
        let archived = IOSCommandTarget.context(hasSession: true, canRenameSession: false, multipleScenes: false)
        #expect(!(try #require(registry.command("rename-session")).isAvailable(in: archived)), "a session that can't be renamed")
    }

    @Test func aNewWindowActivityCarriesTheSession() throws {
        let target = HostSession(host: .remote("h-1"), session: SessionID(host: HostID(rawValue: "studio"), local: "s1"))
        #expect(NewSceneRequest.activity(for: target).activityType == NewSceneRequest.activityType)
        #expect(NewSceneRequest.target(of: NewSceneRequest.activity(for: target)) == target)
        #expect(NewSceneRequest.target(of: NewSceneRequest.activity(for: nil)) == nil, "a plain new window")
    }

    @Test func settingsRowsOpenTheSheetsSections() {
        #expect(IOSSettingsSection.allCases.map(\.pane.id) == ["hosts", "notifications", "about"])
        #expect(IOSSettingsSection(rawValue: "hosts") == .hosts)
        #expect(IOSSettingsSection(rawValue: "notifications") == .notifications)
    }
}
