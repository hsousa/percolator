import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What Settings > Hosts shows: a row per remote host (This Mac is never listed), which buttons apply to the selected
/// one, the empty state and the registry's load problem.
@MainActor
struct HostsPaneModel {
    struct Row: Identifiable, Equatable {
        let ref: HostRef
        let name: String
        let url: String
        let status: String
        /// The host presented another key than the pinned one: only then can it be re-trusted.
        let showsRetrust: Bool
        let conflictWarning: String?
        /// Both sides' versions while connected (`HostVersions`, ADR 0036).
        var versions: String?
        /// Set while the host is connected and its daemon reports no Full Disk Access.
        let fullDiskAccessWarning: String?
        var id: HostRef { ref }
        /// Names are unique (Add Host and Edit refuse a duplicate), so they key the rows.
        var accessibilityID: String { "hosts-row-\(name)" }
    }

    static let emptyText = String(localized: """
        No other Macs yet. Turn on remote access on the other Mac (the `remote` setting in its config.json), \
        then add it here.
        """)
    /// `emptyText` (already localized) with its inline code styled; plain text if it isn't valid Markdown.
    static var emptyMarkdown: AttributedString {
        (try? AttributedString(
            markdown: emptyText, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(emptyText)
    }

    static let conflictWarning = String(localized: "Another host reports the same host id; sessions may be confusing")

    let rows: [Row]
    let loadProblem: String?
    /// False while the registry is read-only (a newer or unreadable `hosts.json`): nothing can be saved.
    let canAdd: Bool
    /// The selected row, if it is still listed.
    let selected: Row?

    var isEmpty: Bool { rows.isEmpty }
    var canEdit: Bool { selected != nil }
    var showsRetrust: Bool { selected?.showsRetrust ?? false }

    init(rows: [Row], loadProblem: HostRegistryLoadProblem?, selection: HostRef?) {
        self.rows = rows
        self.loadProblem = loadProblem.map(Self.text(for:))
        canAdd = switch loadProblem {
        case .newerVersion?, .unreadable?: false
        case .corrupt?, nil: true
        }
        selected = rows.first { $0.ref == selection }
    }

    init(hosts: HostsStore, selection: HostRef?) {
        let app = AppVersion.main()
        let rows = hosts.remotes.map { connection in
            var row = Self.row(
                ref: connection.ref, name: connection.name, url: connection.remote?.url.absoluteString ?? "",
                state: HostStateModel(connection), keyChanged: connection.changedHostKey != nil,
                fullDiskAccess: connection.store.fullDiskAccess
            )
            row.versions = HostVersions.line(
                hostName: connection.name, connection: connection.store.connection, hostProtocol: connection.store.peerProtocol, app: app,
                device: "Mac")
            return row
        }
        self.init(rows: rows, loadProblem: hosts.registry.loadProblem, selection: selection)
    }

    static func row(
        ref: HostRef, name: String, url: String, state: HostStateModel, keyChanged: Bool, fullDiskAccess: Bool? = nil
    ) -> Row {
        let conflict: String? = if case .hostIDConflict = state { conflictWarning } else { nil }
        let isConnected = switch state {
        case .none, .hostIDConflict: true
        default: false
        }
        let access = FullDiskAccessNotice.make(
            fullDiskAccess: fullDiskAccess, isConnected: isConnected, hostName: name, appName: FullDiskAccessNotice.thisAppName
        )
        return Row(
            ref: ref, name: name, url: url, status: status(for: state), showsRetrust: keyChanged,
            conflictWarning: conflict, fullDiskAccessWarning: access?.rowWarning
        )
    }

    /// The state view's title, or "Connected" (a host-id conflict is connected; its warning is separate).
    static func status(for state: HostStateModel) -> String {
        switch state {
        case .none, .hostIDConflict: String(localized: "Connected")
        default: state.title
        }
    }

    static func text(for problem: HostRegistryLoadProblem) -> String {
        switch problem {
        case .newerVersion:
            String(localized: "hosts.json is from a newer version of Percolator, so hosts can't be changed here.")
        case .unreadable: String(localized: "hosts.json can't be read, so hosts can't be changed here.")
        case .corrupt:
            String(localized: "hosts.json was damaged and was moved aside; hosts added before aren't listed.")
        }
    }
}

/// Settings > Hosts' confirmations (remove, re-trust) and the error they may end in.
@MainActor @Observable
final class HostsPaneFlow {
    enum Confirmation: Equatable, Identifiable {
        case remove(HostRef, name: String)
        case retrust(HostRef, name: String)

        var id: String {
            switch self {
            case .remove(let ref, _): "remove-\(ref.rawValue)"
            case .retrust(let ref, _): "retrust-\(ref.rawValue)"
            }
        }

        var title: String {
            switch self {
            case .remove(_, let name): String(localized: "Remove \(name)?")
            case .retrust(_, let name): String(localized: "Trust the new identity of \(name)?")
            }
        }

        var message: String {
            switch self {
            case .remove: String(localized: "This Mac forgets the host. Adding it again pairs it again.")
            case .retrust:
                String(localized: """
                    Only if you know why its key changed (for example, Percolator was reinstalled there).
                    """)
            }
        }

        var actionTitle: String {
            switch self {
            case .remove: String(localized: "Remove")
            case .retrust: String(localized: "Re-trust")
            }
        }
    }

    private(set) var confirmation: Confirmation?
    private(set) var errorMessage: String?
    /// Where this Mac's per-host switches live (`FileQuarantineSetting`): a removed host's goes too.
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    func askRemove(_ connection: HostConnection) { confirmation = .remove(connection.ref, name: connection.name) }
    func askRetrust(_ connection: HostConnection) { confirmation = .retrust(connection.ref, name: connection.name) }
    func cancel() { confirmation = nil }
    func dismissError() { errorMessage = nil }

    /// Carries out the confirmation the dialog presented. It is passed in, not read from `confirmation`: by the time
    /// the button's Task runs, the dialog's dismissal has already cancelled it. A host removed meanwhile is already
    /// what removing it wanted.
    func confirm(_ confirmation: Confirmation, hosts: HostsStore) async {
        if self.confirmation == confirmation { self.confirmation = nil }
        do {
            switch confirmation {
            case .remove(.remote(let id), _):
                do { try await hosts.removeHost(id) } catch HostRegistryError.unknownHost {}
                FileQuarantineSetting.forget(id, defaults: defaults)
            case .retrust(.remote(let id), _):
                try await hosts.retrust(id)
            case .remove(.local, _), .retrust(.local, _):
                return
            }
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }
}

/// Settings > Hosts: the remote hosts this Mac connects to, with Add Host…, Edit…, Re-trust… and Remove…. Always
/// reachable (no window needed), so the first host can be added from here.
struct HostsPane: View {
    /// The host the edit sheet shows (keyed by its ref), with its edit model built once, when Edit… is chosen: the
    /// model reads the Keychain headers, which a sheet built per body evaluation would redo on every status change.
    private struct EditTarget: Identifiable {
        let id: HostRef
        let model: HostEditModel

        @MainActor init(connection: HostConnection, registry: HostRegistry) {
            id = connection.ref
            model = HostEditModel(connection: connection, registry: registry)
        }
    }

    @Environment(AppModel.self) private var app
    @State private var selection: HostRef?
    @State private var flow = HostsPaneFlow()
    @State private var showsAddHost = false
    @State private var editing: EditTarget?

    var body: some View {
        let model = HostsPaneModel(hosts: app.hosts, selection: selection)
        VStack(alignment: .leading, spacing: 0) {
            if let problem = model.loadProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.statusWaiting)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding([.horizontal, .top], Spacing.l)
                    .accessibilityIdentifier("hosts-load-problem")
            }
            if model.isEmpty {
                Text(HostsPaneModel.emptyMarkdown)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("hosts-empty")
            } else {
                List(selection: $selection) {
                    ForEach(model.rows) { row in
                        HostsPaneRow(row: row)
                            .tag(row.ref)
                            .accessibilityIdentifier(row.accessibilityID)
                    }
                }
                .accessibilityIdentifier("hosts-list")
                .contextMenu(forSelectionType: HostRef.self) { _ in } primaryAction: { refs in
                    if let ref = refs.first { edit(ref) }
                }
            }
            buttons(model)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("hosts-pane")
        .onChange(of: app.hostToEdit, initial: true) { takeEditRequest() }
        .task {
            let stores = app.hosts.remotes.map(\.store).filter {
                if case .connected = $0.connection { true } else { false }
            }
            await withTaskGroup(of: Void.self) { group in
                for store in stores {
                    group.addTask { await store.checkFullDiskAccess() }
                }
            }
        }
        .sheet(isPresented: $showsAddHost) { AddHostSheet(scene: nil) }
        .sheet(item: $editing) { target in
            HostEditSheet(model: target.model)
        }
        .confirmationDialog(
            flow.confirmation?.title ?? "", isPresented: confirmationBinding, presenting: flow.confirmation
        ) { confirmation in
            Button(confirmation.actionTitle, role: confirmation.isRemove ? .destructive : nil) {
                let hosts = app.hosts
                Task { await flow.confirm(confirmation, hosts: hosts) }
            }
            .accessibilityIdentifier("hosts-confirm")
            Button("Cancel", role: .cancel) { flow.cancel() }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { flow.dismissError() }
        } message: {
            Text(flow.errorMessage ?? "")
        }
    }

    private func buttons(_ model: HostsPaneModel) -> some View {
        HStack {
            Button("Add Host…") { showsAddHost = true }
                .disabled(!model.canAdd)
                .accessibilityIdentifier("hosts-add")
            Spacer()
            if model.showsRetrust {
                Button("Re-trust…") { act(on: model.selected) { flow.askRetrust($0) } }
                    .accessibilityIdentifier("hosts-retrust")
            }
            Button("Edit…") { if let ref = model.selected?.ref { edit(ref) } }
                .disabled(!model.canEdit)
                .accessibilityIdentifier("hosts-edit")
            Button("Remove…", role: .destructive) { act(on: model.selected) { flow.askRemove($0) } }
                .disabled(!model.canEdit)
                .accessibilityIdentifier("hosts-remove")
        }
        .padding(Spacing.l)
    }

    private var confirmationBinding: Binding<Bool> {
        Binding(get: { flow.confirmation != nil }, set: { if !$0 { flow.cancel() } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { flow.errorMessage != nil }, set: { if !$0 { flow.dismissError() } })
    }

    private func act(on row: HostsPaneModel.Row?, _ action: (HostConnection) -> Void) {
        guard let row, let connection = app.hosts.connection(for: row.ref) else { return }
        action(connection)
    }

    private func edit(_ ref: HostRef) {
        guard ref != .local, let connection = app.hosts.connection(for: ref) else { return }
        editing = EditTarget(connection: connection, registry: app.hosts.registry)
    }

    /// A state view's "Edit…" asked for a host: select and edit it (a host removed meanwhile is dropped).
    private func takeEditRequest() {
        guard app.hostToEdit != nil else { return }
        guard let connection = app.takeHostToEdit() else { return }
        selection = connection.ref
        editing = EditTarget(connection: connection, registry: app.hosts.registry)
    }
}

private extension HostsPaneFlow.Confirmation {
    var isRemove: Bool { if case .remove = self { true } else { false } }
}

private struct HostsPaneRow: View {
    let row: HostsPaneModel.Row

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Text(verbatim: row.name).fontWeight(.medium)
                Spacer()
                Text(row.status).font(.caption).foregroundStyle(.secondary)
            }
            Text(verbatim: row.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            if let versions = row.versions {
                Text(verbatim: versions).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            if let warning = row.conflictWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.statusWaiting)
            }
            if let warning = row.fullDiskAccessWarning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.statusWaiting)
            }
        }
        .padding(.vertical, Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}
