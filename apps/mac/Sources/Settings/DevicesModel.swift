import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// What Settings > Remote's Devices section shows (#964): the picked host's paired devices.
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
        /// Its push state (#1131): registration, kinds, last delivery; `push.canTest` offers Send Test Notification. Nil
        /// (no line) for a device that never registered and isn't a phone: only phones register.
        let push: PushDeliveryPresentation?

        /// `device-connected-<device id>`, on the "Connected" caption (absent while the device isn't connected).
        var connectedAccessibilityID: String { "device-connected-\(id)" }
        /// `device-push-<device id>`, on the push state (title + last delivery).
        var pushAccessibilityID: String { "device-push-\(id)" }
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
                kind: Self.kindText(device.kind), symbol: Self.symbol(device.kind),
                push: device.push != nil || device.kind == .ios ? PushDeliveryPresentation(device.push, now: now, locale: locale) : nil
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

struct DeviceRow<Actions: View, Footer: View>: View {
    private static var iconWidth: CGFloat { 24 }

    let row: DevicesPaneModel.Row
    @ViewBuilder let actions: () -> Actions
    @ViewBuilder let footer: () -> Footer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// A title row (icon, name, the actions on the right), the details under it in line with the name.
    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.m) {
                Image(systemName: row.symbol)
                    .font(.title2)
                    .foregroundStyle(.secondary)
                    .frame(width: Self.iconWidth)
                    .accessibilityHidden(true)
                title
                Spacer(minLength: Spacing.m)
                actions()
            }
            details
                .padding(.leading, Self.iconWidth + Spacing.m)
            footer()
                .padding(.leading, Self.iconWidth + Spacing.m)
        }
    }

    private var title: some View {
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
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            // One Text per line, so a narrow row wraps it as a sentence, never word by word in columns.
            Group {
                if let kind = row.kind {
                    Text(verbatim: "\(kind) · \(row.added)").accessibilityIdentifier("device-kind-\(row.id)")
                } else {
                    Text(verbatim: row.added)
                }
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
            .fixedSize(horizontal: false, vertical: true)
            if let push = row.push { pushLine(push) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, Spacing.xs)
        // A join can flip it twice in quick succession (the invited handshake's connection, then the paired one).
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: row.isConnected)
        // `.contain`, not `.combine`: the "Connected" caption keeps its own identifier.
        .accessibilityElement(children: .contain)
    }

    /// Push state (#1131): what the host holds for the device and how its last push went.
    private func pushLine(_ push: PushDeliveryPresentation) -> some View {
        let text = push.detail.map { "\(push.title) · \($0)" } ?? push.title
        return Text(verbatim: text)
            .font(.caption)
            .foregroundStyle(push.isProblem ? Color.statusWaitingText : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier(row.pushAccessibilityID)
    }
}

/// "Send Test Notification" for one device (#1131) and the outcome under it.
struct DevicePushTestButton: View {
    let row: DevicesPaneModel.Row
    let model: PushTestModel
    let store: DaemonStore
    let disabled: Bool

    var body: some View {
        let title = model.buttonTitle(for: row.id)
        Button {
            let (model, store, id) = (model, store, row.id)
            Task { await model.send(deviceID: id) { try await store.sendPushTest(deviceID: $0) } }
        } label: {
            Label(title, systemImage: "bell.badge").labelStyle(.iconOnly)
        }
        .help(title)
        .fixedSize()
        .disabled(disabled || model.isSending(row.id))
        .accessibilityLabel(title)
        .accessibilityIdentifier("device-push-test-\(row.id)")
    }
}

/// The outcome of the last "Send Test Notification" for one device, under its details.
struct DevicePushTestResult: View {
    let row: DevicesPaneModel.Row
    let model: PushTestModel

    var body: some View {
        if let result = model.result(for: row.id) {
            Text(verbatim: result.text)
                .font(.caption)
                .foregroundStyle(result.isProblem ? Color.statusWaitingText : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("device-push-test-result-\(row.id)")
        }
    }
}
