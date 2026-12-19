import SwiftUI

/// The app's Settings window (⌘,): a sidebar with the App group (General, Notifications, Hosts) and the Host group, led by the
/// host picker (its first row: a Menu in a section header gets a doubled accessibility identifier), whose panes show
/// the picked host (`AppModel.settingsHost`). The selection follows
/// `AppModel.settingsTab`, so the host popover's "Manage Hosts…" and a state view's "Edit…" (`AppModel.hostToEdit`)
/// open it on Hosts.
struct SettingsView: View {
    @Environment(AppModel.self) private var app
    @State private var history = SettingsHistory()

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $app.settingsTab) {
                Section("App") {
                    row("General", "gearshape", .general, id: "general")
                    row("Notifications", "bell", .notifications, id: "notifications")
                    row("Hosts", "desktopcomputer", .hosts, id: "hosts")
                }
                Section("Host") {
                    HostPicker()
                    row("Agents", "cpu", .agents, id: "agents")
                    row("Accounts", "person.2", .accounts, id: "accounts")
                    row("Remote", "antenna.radiowaves.left.and.right", .remoteAccess, id: "remote-access")
                    row("Build queue", "hammer", .buildQueue, id: "build-queue")
                    row("Simulators", "iphone", .simulators, id: "simulators")
                    row("Panels", "rectangle.3.group", .panels, id: "panels")
                    row("Session naming", "textformat", .sessionNaming, id: "session-naming")
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 190, max: 240)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            // The one stack of the window's detail column: panes push pages onto it (`SettingsPage`).
            NavigationStack(path: $history.pages) {
                detail.navigationTitle(title(app.settingsTab)).toolbar { SettingsNavigationToolbar(history: history) }
            }
            .environment(history)
        }
        // Fits a 1024x768 screen with the Dock (the UI-test VM): window chrome adds ~90 pt to the content height.
        // The window's own size and resizability: `SettingsWindowSizing` (the scene ignores this frame's ideal/max).
        .frame(
            minWidth: SettingsWindowSizing.minSize.width, maxWidth: .infinity,
            minHeight: SettingsWindowSizing.minSize.height, maxHeight: .infinity
        )
        .onChange(of: app.settingsTab) { history.reset() }
        .onChange(of: app.settingsHost) { history.reset() }
        .onChange(of: history.pages) { old, new in history.pagesChanged(from: old, to: new) }
        .background(SettingsWindowSizing().frame(width: 0, height: 0).accessibilityHidden(true))
    }

    private func row(_ title: LocalizedStringKey, _ symbol: String, _ tab: SettingsTab, id: String) -> some View {
        Label(title, systemImage: symbol)
            .tag(tab)
            .accessibilityIdentifier("settings-pane-\(id)")
    }

    /// The sidebar's label: every pane shows its title in the toolbar, so the window doesn't change with the pane.
    private func title(_ tab: SettingsTab) -> LocalizedStringKey {
        switch tab {
        case .general: "General"
        case .notifications: "Notifications"
        case .hosts: "Hosts"
        case .agents: "Agents"
        case .accounts: "Accounts"
        case .remoteAccess: "Remote"
        case .buildQueue: "Build queue"
        case .simulators: "Simulators"
        case .panels: "Panels"
        case .sessionNaming: "Session naming"
        }
    }

    @ViewBuilder private var detail: some View {
        switch app.settingsTab {
        case .general: GeneralPane()
        case .notifications: NotificationsPane()
        case .hosts: HostsPane()
        case .agents: HostPaneContainer { AgentsPane(host: $0).id($0.ref) }
        case .accounts: HostPaneContainer { AccountsPane(host: $0).id($0.ref) }
        case .remoteAccess: HostPaneContainer { RemoteAccessPane(host: $0).id($0.ref) }
        case .buildQueue: HostPaneContainer { BuildQueuePane(host: $0).id($0.ref) }
        case .simulators: HostPaneContainer { SimulatorsPane(host: $0).id($0.ref) }
        case .panels: HostPaneContainer { PanelsPane(host: $0).id($0.ref) }
        case .sessionNaming: HostPaneContainer { SessionNamingPane(host: $0).id($0.ref) }
        }
    }
}

/// The pages panes pushed onto the Settings window's stack, and the ones Back popped (for Forward).
@Observable @MainActor final class SettingsHistory {
    var pages: [SettingsPage] = []
    private(set) var forward: [SettingsPage] = []
    private var goingForward = false

    func back() { if let page = pages.popLast() { forward.append(page) } }

    func goForward() {
        guard let page = forward.popLast() else { return }
        goingForward = true
        pages.append(page)
    }

    func reset() { pages = []; forward = [] }

    /// A new push (not Forward) drops what Back popped.
    func pagesChanged(from old: [SettingsPage], to new: [SettingsPage]) {
        if new.count > old.count, !goingForward { forward = [] }
        goingForward = false
    }
}

/// Back and Forward, always in the window toolbar like System Settings': the title bar is the same height on every pane and
/// page. A pushed page has its own toolbar, so it declares these too.
struct SettingsNavigationToolbar: ToolbarContent {
    let history: SettingsHistory

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.backward") { history.back() }
                .disabled(history.pages.isEmpty)
                .accessibilityIdentifier("settings-back")
            Button("Forward", systemImage: "chevron.forward") { history.goForward() }
                .disabled(history.forward.isEmpty)
                .accessibilityIdentifier("settings-forward")
        }
    }
}
