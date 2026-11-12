import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What Settings > Devices shows: the picked host's paired devices and its remote listener's status.
struct DevicesPaneModel {
    struct Row: Identifiable, Equatable {
        let id: String
        let name: String
        /// `device-row-<name>`, with the device id appended when another device has the same name (ids stay unique).
        let accessibilityID: String
        let added: String
        let lastSeen: String
        /// The device has a live connection now (`Device.connected == true`): "Connected" replaces the last-seen caption.
        /// False when the daemon doesn't say (an older daemon).
        let isConnected: Bool
        /// The device this connection came from (`Device.isCurrent == true`): tagged "This device".
        let isCurrent: Bool
        /// What kind of device it is (`Device.kind`, #433): nil when the daemon doesn't know yet (not seen since it
        /// learned kinds) or for a kind a person never pairs (test, tool).
        let kind: String?
        /// SF Symbol for the kind; generic when unknown.
        let symbol: String

        /// `device-connected-<device id>`, on the "Connected" caption (absent while the device isn't connected).
        var connectedAccessibilityID: String { "device-connected-\(id)" }
    }

    static let connectedText = String(localized: "Connected")
    static let thisDeviceText = String(localized: "This device")

    static let emptyText = String(localized: "No paired devices.")

    let rows: [Row]
    let status: String
    let selected: Row?

    var isEmpty: Bool { rows.isEmpty }

    init(
        devices: [Device], remoteStatus: RemoteStatus?, selection: String? = nil, now: Date = .now,
        locale: Locale = .current, timeZone: TimeZone = .current
    ) {
        var seen: Set<String> = []
        rows = devices.map { device in
            let unique = seen.insert(device.name).inserted
            return Row(
                id: device.id, name: device.name,
                accessibilityID: unique ? "device-row-\(device.name)" : "device-row-\(device.name)-\(device.id)",
                added: Self.addedCaption(device.addedAt, locale: locale, timeZone: timeZone),
                lastSeen: Self.lastSeenCaption(device.lastSeen, now: now, locale: locale),
                isConnected: device.connected == true, isCurrent: device.isCurrent == true,
                kind: Self.kindText(device.kind), symbol: Self.symbol(device.kind)
            )
        }
        status = Self.statusText(remoteStatus)
        selected = rows.first { $0.id == selection }
    }

    /// The devices of the host whose store this is.
    @MainActor init(store: DaemonStore, selection: String? = nil, now: Date = .now) {
        self.init(devices: store.devices, remoteStatus: store.remoteStatus, selection: selection, now: now)
    }

    static func kindText(_ kind: ClientKind?) -> String? {
        switch kind {
        case .ios: String(localized: "iPhone or iPad")
        case .mac: String(localized: "Mac")
        case .cli: String(localized: "Command line")
        case .test, .tool, nil: nil
        }
    }

    static func symbol(_ kind: ClientKind?) -> String {
        switch kind {
        case .ios: "iphone"
        case .mac: "laptopcomputer"
        case .cli: "terminal"
        case .test, .tool, nil: "desktopcomputer"
        }
    }

    /// Revoking is refused while the host reconnects.
    static func canEdit(readOnly: Bool) -> Bool { !readOnly }

    static func statusText(_ status: RemoteStatus?) -> String {
        guard let status else { return String(localized: "Remote access status unknown") }
        guard status.enabled else { return String(localized: "Remote access off") }
        if let failure = status.failure { return failure }
        guard !status.listening.isEmpty else { return String(localized: "Remote access on, not listening yet") }
        return String(localized: "Listening on \(status.listening.joined(separator: ", "))")
    }

    static func lastSeenCaption(_ date: Date?, now: Date, locale: Locale = .current) -> String {
        guard let date else { return String(localized: "Last seen never") }
        guard now.timeIntervalSince(date) >= 60 else { return String(localized: "Last seen just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .full
        return String(localized: "Last seen \(formatter.localizedString(for: date, relativeTo: now))")
    }

    static func addedCaption(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)
        style.timeZone = timeZone
        return String(localized: "Added \(date.formatted(style))")
    }

    static func revokeTitle(for device: Device) -> String { String(localized: "Revoke \(device.name)?") }

    static func revokeMessage(for device: Device) -> String {
        let base = String(localized: "\(device.name) loses access immediately and has to pair again.")
        guard device.isCurrent == true else { return base }
        return base + " " + String(localized: "This is the device you're connected from. Revoking it ends this connection.")
    }
}

/// Revoking one of This Mac's devices: a confirmation, then `device.revoke`. The list itself changes only with the
/// daemon's `devices` event; a device that vanished meanwhile is said so and the list is read again.
@MainActor @Observable
final class DeviceRevokeFlow {
    private(set) var pending: Device?
    private(set) var errorMessage: String?

    func ask(_ device: Device) { pending = device }
    func cancel() { pending = nil }
    func dismissError() { errorMessage = nil }

    /// Revokes the device the dialog presented. It is passed in, not read from `pending`: by the time the button's Task
    /// runs, the dialog's dismissal has already cancelled it.
    func confirm(_ device: Device, store: DaemonStore) async {
        if pending == device { pending = nil }
        do {
            try await store.revokeDevice(device.id)
        } catch let error as ProtocolError where error.code == .notFound {
            errorMessage = String(localized: "\(device.name) was already removed.")
            try? await store.refreshRemote()
        } catch {
            errorMessage = ErrorMessage.text(for: error)
        }
    }
}

/// Settings > Devices: the devices paired with the picked host, Revoke… with a confirmation (the current device says
/// so). The remote listener is Settings > Remote access. `device.list` works with remote access off, so devices stay revocable.
struct DevicesPane: View {
    let host: HostScope
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var selection: String?
    @State private var flow = DeviceRevokeFlow()

    var body: some View {
        let model = DevicesPaneModel(store: host.store, selection: selection)
        VStack(alignment: .leading, spacing: 0) {
            if model.isEmpty {
                Text(DevicesPaneModel.emptyText)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("devices-empty")
            } else {
                List(selection: $selection) {
                    ForEach(model.rows) { row in
                        DeviceRow(row: row)
                            .tag(row.id)
                            .accessibilityIdentifier(row.accessibilityID)
                    }
                }
                .accessibilityIdentifier("devices-list")
            }
            HStack {
                Spacer()
                Button("Revoke…", role: .destructive) {
                    if let id = model.selected?.id, let device = host.store.devices.first(where: { $0.id == id }) {
                        flow.ask(device)
                    }
                }
                .disabled(model.selected == nil || !DevicesPaneModel.canEdit(readOnly: readOnly))
                .accessibilityIdentifier("device-revoke")
            }
            .padding(Spacing.l)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("devices-pane")
        // One read on appear; after that the daemon's `devices` event keeps the list current.
        .task { try? await host.store.refreshRemote() }
        .confirmationDialog(
            flow.pending.map(DevicesPaneModel.revokeTitle(for:)) ?? "", isPresented: confirmationBinding,
            presenting: flow.pending
        ) { device in
            Button("Revoke", role: .destructive) {
                // The host may have gone read-only (reconnecting) while the dialog was up.
                guard DevicesPaneModel.canEdit(readOnly: readOnly) else { return }
                let store = host.store
                Task { await flow.confirm(device, store: store) }
            }
            .accessibilityIdentifier("device-revoke-confirm")
            Button("Cancel", role: .cancel) { flow.cancel() }
        } message: { device in
            Text(DevicesPaneModel.revokeMessage(for: device))
        }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { flow.dismissError() }
        } message: {
            Text(flow.errorMessage ?? "")
        }
    }

    private var confirmationBinding: Binding<Bool> {
        Binding(get: { flow.pending != nil }, set: { if !$0 { flow.cancel() } })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { flow.errorMessage != nil }, set: { if !$0 { flow.dismissError() } })
    }
}

private struct DeviceRow: View {
    let row: DevicesPaneModel.Row
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: row.symbol)
                .font(.title2)
                .foregroundStyle(.secondary)
                .frame(width: 24)
                .accessibilityHidden(true)
            details
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                Text(verbatim: row.name).fontWeight(.medium)
                if row.isCurrent {
                    Text(DevicesPaneModel.thisDeviceText)
                        .font(.caption2)
                        .padding(.horizontal, Spacing.xs)
                        .background(.quaternary, in: Capsule())
                        .accessibilityIdentifier("device-current-\(row.id)")
                }
            }
            HStack(spacing: Spacing.xs) {
                if let kind = row.kind {
                    Text(verbatim: "\(kind) ·").accessibilityIdentifier("device-kind-\(row.id)")
                }
                Text(verbatim: "\(row.added) ·")
                if row.isConnected {
                    HStack(spacing: Spacing.xs) {
                        Circle().fill(.green).frame(width: 6, height: 6).accessibilityHidden(true)
                        Text(DevicesPaneModel.connectedText)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier(row.connectedAccessibilityID)
                    .transition(.opacity)
                } else {
                    Text(verbatim: row.lastSeen).transition(.opacity)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, Spacing.xs)
        // A join can flip it twice in quick succession (the invited handshake's connection, then the paired one).
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: row.isConnected)
        // `.contain`, not `.combine`: the "Connected" caption keeps its own identifier.
        .accessibilityElement(children: .contain)
    }
}
