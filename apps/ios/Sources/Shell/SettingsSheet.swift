import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

struct SettingsSheet: View {
    let hosts: HostsStore
    let flavor: AppFlavor
    /// Push (#1128): its settings show under Notifications; it holds the permission state too.
    let push: IOSPush?
    /// The section to show first (`IOSSettingsSection`: a palette Settings row, #1082); nil = the top.
    var section: IOSSettingsSection?
    /// The page to open on (#1099: a host's, or a project's on its host's); nil = the top.
    var route: IOSSettingsRoute?
    /// A host's project icon images (#1583).
    var icons: @MainActor (HostRef) -> ProjectIconCache? = { _ in nil }
    /// A change that failed after its page was closed (#1583); the shell shows it once Settings is closed too.
    var lateError: Binding<String?> = .constant(nil)
    /// Pair a Host…: the shell closes Settings and shows the pairing sheet.
    var pair: () -> Void = {}
    /// `-UITesting`: no system notification state (the UI-test simulator's centre never answers, #105): shown as
    /// not determined, as the Mac shows its Null center.
    var isUITesting = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var notificationPermission: NotificationPermission?
    /// The pushed pages (#1099), seeded from `route`; a host's leave with it (`IOSSettingsRoute.kept`).
    @State private var path: [IOSSettingsRoute] = []
    @State private var seeded = false

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { proxy in
                form
                    .onAppear { if let section { proxy.scrollTo(section, anchor: .top) } }
                    .task { await refreshNotificationPermission() }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .active { Task { await refreshNotificationPermission() } }
                    }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { doneButton }
            .navigationDestination(for: IOSSettingsRoute.self) { route in
                page(route).toolbar { doneButton }
            }
        }
        .onAppear {
            guard !seeded else { return }
            seeded = true
            guard let route else { return }
            // Opens on the page: no push animation over the top.
            var opening = Transaction()
            opening.disablesAnimations = true
            withTransaction(opening) { path = route.path }
        }
        .alert("Couldn’t do that", isPresented: Binding(get: { lateError.wrappedValue != nil }, set: { if !$0 { lateError.wrappedValue = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: lateError.wrappedValue ?? "")
        }
        .onChange(of: hosts.hosts.map(\.ref)) { _, refs in path = IOSSettingsRoute.kept(path, hosts: Set(refs)) }
    }

    @ToolbarContentBuilder private var doneButton: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button(role: .confirm) { dismiss() }
                .accessibilityIdentifier("settings.done")
        }
    }

    @ViewBuilder private func page(_ route: IOSSettingsRoute) -> some View {
        if let host = hosts.hosts.first(where: { $0.ref == route.host }) {
            switch route {
            case .host: HostSettingsPage(host: host, hosts: hosts)
            case .project(_, let project): ProjectSettingsPage(host: host, project: project, icons: icons(host.ref))
            case .projectEditor(_, let project): ProjectEditorPage(host: host, project: project, icons: icons(host.ref)) { lateError.wrappedValue = $0 }
            case .hostSimulatorServices: HostSimulatorServicesPage(host: host)
            case .projectSimulatorServices(_, let project): ProjectSimulatorServicesPage(host: host, project: project)
            case .hostPanels: PanelsSettingsPage(host: host, project: nil)
            case .projectPanels(_, let project): PanelsSettingsPage(host: host, project: project)
            case .panel(_, let scope, let name): PanelSettingsPage(host: host, scope: scope, name: name)
            }
        } else {
            ContentUnavailableView("Host Unavailable", systemImage: "network.slash", description: Text("This host is no longer paired."))
                .emptyStateFill()
        }
    }

    private func hostRow(_ host: HostConnection) -> some View {
        let page = HostSettingsPageModel(host)
        return NavigationLink(value: IOSSettingsRoute.host(host.ref)) {
            Label {
                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text(verbatim: page.name)
                    Text(page.status).font(.footnote).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: "desktopcomputer").foregroundStyle(page.dot.color)
            }
        }
        .accessibilityIdentifier("settings.host-\(host.name)")
    }

    private func refreshNotificationPermission() async {
        if let push {
            await push.refreshPermission()
            notificationPermission = push.permission
        } else {
            notificationPermission = isUITesting ? .notDetermined : await NotificationPermissionSection.read()
        }
    }

    private var form: some View {
        Form {
            Section("Hosts") {
                // The first section: a palette "Hosts" row opens the top (no scroll target).
                ForEach(hosts.hosts, id: \.ref) { hostRow($0) }
                Button("Pair a Host…", action: pair)
                    .accessibilityIdentifier("settings.pair")
            }
            NotificationPermissionSection(permission: notificationPermission, refresh: refreshNotificationPermission)
            if let push { PushSettingsSection(push: push, hosts: hosts) }
            Section {
                LabeledContent("Version", value: AppVersion.main().display)
                    .id(IOSSettingsSection.about)
                LabeledContent("Build", value: flavor.build.rawValue)
                LabeledContent("Protocol", value: "\(ProtocolVersion.current)")
                LogExportRow(hosts: hosts, flavor: flavor, isUITesting: isUITesting)
            } header: {
                Text("About")
            } footer: {
                Text("Pairs with hosts running \(flavor.macAppName). \(HostVersions.window())")
            }
        }
    }
}
