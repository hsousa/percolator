import Foundation
import PercolatorClient
import PercolatorUI
import SwiftUI
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct SettingsHostPickerTests {
    typealias F = HostScopeFixtures

    /// A throwaway `UserDefaults` domain, so a test never touches the developer's `settings-host`.
    private static func defaults() -> UserDefaults {
        let name = "settings-host-picker-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func theRowsAreThisMacThenEveryRemoteWithTheShownOneChecked() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostPickerModel(hosts: hosts, selected: studio.ref)
        #expect(model.rows.map(\.name) == ["This Mac", "Studio"])
        #expect(model.rows.map(\.isSelected) == [false, true])
        #expect(model.shown?.name == "Studio")
        #expect(model.rows.map(\.accessibilityID) == ["settings-host-This Mac", "settings-host-Studio"])
    }

    @Test func nilSelectionShowsThisMac() throws {
        let hosts = F.hosts()
        try hosts.addHost(name: "Studio", url: F.url("studio"))
        let model = HostPickerModel(hosts: hosts, selected: nil)
        #expect(model.shown?.name == "This Mac")
    }

    @Test func aRemoteThatHasNotConnectedShowsItsStateInTheDotAndCaption() throws {
        let hosts = F.hosts()
        try hosts.addHost(name: "Studio", url: F.url("studio"))
        let studio = try #require(HostPickerModel(hosts: hosts, selected: nil).rows.last)
        #expect(studio.dot == .connecting)
        #expect(studio.caption == "connecting…")
    }

    @Test func theDefaultIsTheActiveWindowsHostElseThisMac() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts, defaults: Self.defaults())
        #expect(app.settingsHost == nil)
        app.mainWindowHost = studio.ref
        #expect(app.settingsHost == studio.ref)
    }

    @Test func anExplicitPickIsRememberedOverTheWindowsHost() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts, defaults: Self.defaults())
        app.mainWindowHost = studio.ref
        app.settingsHost = nil
        #expect(app.settingsHost == nil)
    }

    @Test func thePickSurvivesARelaunch() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let defaults = Self.defaults()
        AppModel(options: F.options(), hosts: hosts, defaults: defaults).settingsHost = studio.ref
        #expect(defaults.string(forKey: AppModel.settingsHostKey) == studio.ref.rawValue)
        let again = AppModel(options: F.options(), hosts: hosts, defaults: defaults)
        #expect(again.settingsHost == studio.ref)
    }

    @Test func aRemovedRememberedHostFallsBackToTheWindowsHostThenThisMac() async throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts, defaults: Self.defaults())
        app.settingsHost = studio.ref
        try await hosts.removeHost(studio.remote!.id)
        #expect(app.settingsHost == nil)
        #expect(app.shownScope(for: app.settingsHost) === app.local)
    }

    @Test func theGearOpensAccountsForThePopoversHostAndManageStaysOnHosts() throws {
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts, defaults: Self.defaults())
        app.settingsHost = studio.ref
        app.settingsTab = .accounts
        #expect(app.settingsHost == studio.ref)
        app.hostToEdit = studio.ref
        #expect(app.settingsTab == .hosts)
    }

    @Test func aReconnectingStoreMakesHostPanesReadOnly() {
        #expect(HostPaneDisplay.isReconnecting(.reconnecting(attempt: 1)))
        #expect(!HostPaneDisplay.isReconnecting(.connected(daemonVersion: "test")))
        #expect(!HostPaneDisplay.isReconnecting(.connecting))
    }

    /// I1: a remote that drops while its pane shows keeps the pane, read-only (an open sign-in or pairing sheet
    /// survives the blip); one picked while unreachable, or still on its first connect, shows its state.
    @Test func aReconnectingRemoteKeepsTheContentItShowedReadOnly() {
        let reconnecting = DaemonStore.Connection.reconnecting(attempt: 1)
        let state = HostStateModel.make(status: .connected, connection: reconnecting, name: "Studio")
        #expect(state.isReconnecting)
        #expect(HostPaneDisplay.make(state: state, connection: reconnecting, showedContent: true) == .content(readOnly: true))
        #expect(HostPaneDisplay.make(state: state, connection: reconnecting, showedContent: false) == .state)

        let first = HostStateModel.make(status: .connecting, connection: .connecting, name: "Studio")
        #expect(HostPaneDisplay.make(state: first, connection: .connecting, showedContent: true) == .state)

        let connected = DaemonStore.Connection.connected(daemonVersion: "test")
        let up = HostStateModel.make(status: .connected, connection: connected, name: "Studio")
        #expect(HostPaneDisplay.make(state: up, connection: connected, showedContent: false) == .content(readOnly: false))
    }

    /// This Mac never has a host state: content always, read-only while its store reconnects.
    @Test func thisMacShowsContentReadOnlyOnlyWhileReconnecting() {
        #expect(HostPaneDisplay.make(state: .none, connection: .reconnecting(attempt: 2), showedContent: false) == .content(readOnly: true))
        #expect(HostPaneDisplay.make(state: .none, connection: .connecting, showedContent: false) == .content(readOnly: false))
    }

    /// I3: a UI-test or hosted unit-test app keeps the pick in memory only (never the app's real defaults); an injected
    /// store always wins.
    @Test func theRememberedPickStaysInMemoryUnderTests() {
        let uiTesting = LaunchOptions(arguments: ["Percolator", "-UITesting"], environment: [:])
        let unitTesting = LaunchOptions(arguments: ["Percolator"], environment: ["XCTestConfigurationFilePath": "/x"])
        let normal = LaunchOptions(arguments: ["Percolator"], environment: [:])
        #expect(AppModel.settingsHostDefaults(nil, options: uiTesting) == nil)
        #expect(AppModel.settingsHostDefaults(nil, options: unitTesting) == nil)
        #expect(AppModel.settingsHostDefaults(nil, options: normal) === UserDefaults.standard)
        let injected = Self.defaults()
        #expect(AppModel.settingsHostDefaults(injected, options: uiTesting) === injected)
    }

    @Test func aUITestingAppRemembersThePickWithoutWritingTheAppsDefaults() throws {
        let before = UserDefaults.standard.string(forKey: AppModel.settingsHostKey)
        let hosts = F.hosts()
        let studio = try hosts.addHost(name: "Studio", url: F.url("studio"))
        let app = AppModel(options: F.options(), hosts: hosts)
        app.settingsHost = studio.ref
        #expect(app.settingsHost == studio.ref)
        #expect(UserDefaults.standard.string(forKey: AppModel.settingsHostKey) == before)
    }
}
