import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Project settings > Xcode (ADR 0031, #1067): Default or one of the host's installed Xcodes, host-local. Ids
/// `settings-xcode*`.
struct ProjectXcodeSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    @State private var installed: [XcodeInstall]?

    var body: some View {
        let model = XcodePickerModel(installed: installed, choice: project.xcode, scope: .project)
        Section {
            LabeledContent("Xcode") {
                HStack(spacing: Spacing.m) {
                    Picker("Xcode", selection: selection(model)) {
                        ForEach(model.options) { option in Text(verbatim: option.title).tag(option.choice) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("settings-xcode")
                    HostScopeCell(id: "settings-scope-xcode")
                }
            }
            if model.showsNoneInstalled {
                Text(verbatim: XcodePickerModel.noneInstalled).foregroundStyle(.secondary)
                    .accessibilityIdentifier("settings-xcode-none")
            }
        } header: {
            Text("Xcode")
        } footer: {
            Text(verbatim: XcodePickerModel.notice)
        }
        // Again once the host is back (a read before or during a disconnect failed).
        .task(id: InstalledXcodes.key(host)) { installed = await InstalledXcodes.read(host.store) ?? installed }
    }

    private func selection(_ model: XcodePickerModel) -> Binding<String?> {
        Binding(
            get: { model.selection },
            set: { [scene, store = host.store, id = project.id] choice in
                guard choice != model.selection else { return }
                perform(scene) { try await store.setProjectXcode(id, xcode: choice) }
            }
        )
    }
}

/// Project settings > UI tests without a VM (#1011): whether this host's screen may run the project's Mac UI tests when
/// there is no VM, host-local. Default (agents: VM only), May use this screen, Never on this screen. Ids `settings-ui-tests-screen*`.
struct ProjectUITestsScreenSection: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let model = UITestsScreenPickerModel(choice: project.uiTestsScreen)
        Section {
            LabeledContent(UITestsScreenPickerModel.title) {
                HStack(spacing: Spacing.m) {
                    Picker(UITestsScreenPickerModel.title, selection: selection(model)) {
                        ForEach(model.options) { option in Text(verbatim: option.title).tag(option.choice) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .accessibilityIdentifier("settings-ui-tests-screen")
                    HostScopeCell(id: "settings-scope-ui-tests-screen")
                }
            }
        } header: {
            Text(verbatim: UITestsScreenPickerModel.title)
        } footer: {
            Text(verbatim: UITestsScreenPickerModel.notice)
        }
    }

    private func selection(_ model: UITestsScreenPickerModel) -> Binding<Bool?> {
        Binding(
            get: { model.selection },
            set: { [scene, store = host.store, id = project.id] choice in
                guard choice != model.selection else { return }
                perform(scene) { try await store.setProjectUITestsScreen(id, allowed: choice) }
            }
        )
    }
}

/// The "Xcode" submenu of a session's context menu in the sidebar (#1067): Inherit (the project's) or one installed Xcode.
/// `installed` is the sidebar's read: a menu's content builds only when it opens.
struct SessionXcodeMenu: View {
    let session: Session
    let projectChoice: String?
    let installed: [XcodeInstall]?
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        let model = XcodePickerModel(installed: installed, choice: session.xcode, scope: .session(projectChoice: projectChoice))
        Menu("Xcode") {
            Picker("Xcode", selection: selection(model)) {
                ForEach(model.options) { option in Text(verbatim: option.title).tag(option.choice) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Text(verbatim: XcodePickerModel.notice)
        }
        .accessibilityIdentifier("session-menu-xcode")
    }

    private func selection(_ model: XcodePickerModel) -> Binding<String?> {
        Binding(
            get: { model.selection },
            set: { [scene, store = host.store, id = session.id] choice in
                guard choice != model.selection else { return }
                perform(scene) { try await store.setSessionXcode(id, xcode: choice) }
            }
        )
    }
}

enum InstalledXcodes {
    /// Read again per host and each time it connects.
    struct Key: Hashable {
        var host: HostRef
        var connected: Bool
    }

    @MainActor static func key(_ host: HostScope) -> Key {
        if case .connected = host.store.connection { Key(host: host.ref, connected: true) } else { Key(host: host.ref, connected: false) }
    }

    /// The host's installed Xcodes; nil when they couldn't be read (disconnected, an older daemon).
    @MainActor static func read(_ store: DaemonStore) async -> [XcodeInstall]? {
        guard case .connected = store.connection else { return nil }
        return try? await store.listXcodes()
    }
}
