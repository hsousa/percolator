import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The sidebar toolbar's sort menu (#304, `sidebar-sort-menu`), beside Add Project: Projects Manual / Alphabetical,
/// Sessions Manual / Recent activity (checkmarks from the host's `DaemonStore.sidebar`), then New Group…. A choice sends
/// `sidebar.apply`; the checkmark follows the daemon's `sidebar` event. Refusals go to the window's alert.
struct SidebarSortMenu: View {
    let scene: SceneModel
    let host: HostScope
    let onNewGroup: () -> Void

    var body: some View {
        let layout = host.store.sidebar
        Menu {
            // Toggles in a menu get no accessibility id on macOS 27 (they read `menuAction:`): UI tests take them by
            // title, Projects' before Sessions' ("Manual" is in both).
            Section("Projects") {
                choice("Manual", isOn: layout.projectSort == .manual, op: .setProjectSort(.manual))
                choice("Alphabetical", isOn: layout.projectSort == .alphabetical, op: .setProjectSort(.alphabetical))
            }
            Section("Sessions") {
                choice("Manual", isOn: layout.sessionSort == .manual, op: .setSessionSort(.manual))
                choice("Recent Activity", isOn: layout.sessionSort == .recentActivity, op: .setSessionSort(.recentActivity))
            }
            Divider()
            Button("New Group…", action: onNewGroup)
                .accessibilityIdentifier("sidebar-new-group")
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .help("Sort projects and sessions, or add a group")
        .accessibilityIdentifier("sidebar-sort-menu")
    }

    private func choice(_ title: LocalizedStringKey, isOn: Bool, op: SidebarOp) -> some View {
        Toggle(title, isOn: Binding(get: { isOn }, set: { if $0, !isOn { apply(op) } }))
    }

    private func apply(_ op: SidebarOp) {
        let store = host.store
        Task {
            do { _ = try await store.applySidebar([op]) } catch {
                scene.errorMessage = UserMessage.text(for: error)
            }
        }
    }
}
