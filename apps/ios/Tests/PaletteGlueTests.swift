import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing
@testable import PercolatorCompanion

/// The iOS palette's glue (#1082): what the host can do, which commands it runs, New Window's activity.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PaletteGlueTests {
    /// New Session's page on both (#1083); New Window only on an iPad; no Finder.
    @Test func onlyAnIPadOpensNewWindowsAndNothingRevealsInFinder() {
        #expect(IOSPaletteActions.capabilities(multipleScenes: true) == [.newWindow, .newSession])
        #expect(IOSPaletteActions.capabilities(multipleScenes: false) == [.newSession])
    }

    @Test func iOSRunsOnlyTheCommandsItHasAndTheRestAreUnsupported() throws {
        let phone = IOSCommandTarget.context(hasSession: true, multipleScenes: false)
        let registry = AppCommandRegistry.builtIn
        let available = Set(registry.commands.filter { $0.isAvailable(in: phone) }.map(\.id))
        #expect(available == ["add-host", "command-palette", "new-session", "new-terminal", "show-diff", "show-files"])
        let pad = IOSCommandTarget.context(hasSession: true, multipleScenes: true)
        #expect(try #require(registry.command("new-window")).isAvailable(in: pad))
        #expect(!(try #require(registry.command("show-tasks")).isAvailable(in: pad)))
        let noSession = IOSCommandTarget.context(hasSession: false, multipleScenes: false)
        #expect(!(try #require(registry.command("new-terminal")).isAvailable(in: noSession)), "the command's own rule still applies")
    }

    @Test func aNewWindowActivityCarriesTheSession() throws {
        let target = HostSession(host: .remote("h-1"), session: SessionID(host: HostID(rawValue: "studio"), local: "s1"))
        #expect(NewSceneRequest.activity(for: target).activityType == NewSceneRequest.activityType)
        #expect(NewSceneRequest.target(of: NewSceneRequest.activity(for: target)) == target)
        #expect(NewSceneRequest.target(of: NewSceneRequest.activity(for: nil)) == nil, "a plain new window")
    }

    @Test func settingsRowsOpenTheSheetsSections() {
        #expect(IOSSettingsSection.allCases.map(\.pane.id) == ["hosts", "about"])
        #expect(IOSSettingsSection(rawValue: "hosts") == .hosts)
    }
}
