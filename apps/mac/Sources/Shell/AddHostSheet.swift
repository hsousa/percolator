import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Add Host flow, from an address or an invitation link: the form here, the add and its follow in PercolatorUI
/// `HostPairing` (shared with the iOS pairing sheet).
/// - Address: a validated form → the host's pairing code while it waits for approval → connected.
/// - Invitation link: the link's preview (name, addresses, key) → connected, with no code (the key comes from the link).
///   Every route unreachable keeps the sheet open with Try again.
///
/// A host added here that doesn't end up connected (refused, cancelled, the sheet closed) is removed again, so a
/// half-added host never lingers and Connect can try again. A link for a host already added re-invites that host,
/// which is never removed here.
@MainActor @Observable
final class AddHostModel {
    struct Header: Identifiable, Equatable, Sendable {
        let id: UUID
        var name: String
        var value: String

        init(name: String = "", value: String = "") {
            id = UUID()
            self.name = name
            self.value = value
        }
    }

    enum Mode: String, CaseIterable, Sendable {
        case link, address
    }

    enum Phase: Equatable, Sendable {
        case form
        case connecting
        case awaiting(code: String)
        /// Link mode: no route answered; the store keeps retrying and Try again starts over now.
        case unreachable(String)
        /// Back to the form, with why.
        case failed(String)
        case connected
    }

    enum Message {
        static let name = String(localized: "Enter a name for the host.")
        static let url = String(localized: "Enter a ws:// or wss:// URL, for example wss://studio.example.com.")
        static let headerName = String(localized: "Every header needs a name.")
        static let duplicateHeader = String(localized: "Each header name can only be used once.")
        static let reservedName = String(localized: "This name is used by this Mac. Choose another one.")
        static let duplicateName = String(localized: "A host with this name already exists. Choose another one.")
        static let removed = HostPairing.Message.removed
        static let link = String(localized: "Paste an invitation link.")

        static func unreachable(name: String, routes: String) -> String {
            HostPairing.Message.unreachable(name: name, routes: routes)
        }

        static func removalFailed(_ reason: String) -> String {
            HostPairing.Message.removalFailed(reason)
        }
    }

    /// How the pairing's messages name this device.
    static let device = String(localized: "Mac")

    /// Switching to Address drops a name the link filled in (unedited); back to the link fills it in again.
    var mode: Mode = .address {
        didSet { modeChanged() }
    }
    var name = ""
    var url = ""
    /// Link mode's text, parsed once per change (`linkInput`); a different link resets `name` to that link's default.
    var linkText = "" {
        didSet { linkChanged() }
    }
    /// What the link field holds (link mode), as of the last change to `linkText`.
    private(set) var linkInput: InvitationLinkInput = .empty
    /// Optional headers (Cloudflare Access service tokens); rows left blank are ignored.
    var headers: [Header] = []
    /// The add and its follow.
    let pairing = HostPairing(device: AddHostModel.device)
    /// Why the form was refused before anything was added (nil once edited past it or submitted again).
    private var formError: String?
    /// The clock the link's (advisory) expiry is checked against; tests replace it.
    @ObservationIgnored var now: @Sendable () -> Date = Date.init
    /// The link the name was last defaulted from.
    @ObservationIgnored private var namedLink: Data?
    /// The name the link filled in (nil once none applies).
    @ObservationIgnored private var defaultedName: String?
    /// The link text an opened URL put in place (#524): while the field still holds it, Return never connects.
    private var openedLink: String?

    var phase: Phase {
        switch pairing.phase {
        case .idle: formError.map(Phase.failed) ?? .form
        case .connecting: .connecting
        case .awaiting(let code): .awaiting(code: code)
        case .unreachable(let message): .unreachable(message)
        case .failed(let message): .failed(message)
        case .connected: .connected
        }
    }

    var addedHost: HostRef? { pairing.addedHost }
    var connectedHost: HostRef? { pairing.connectedHost }
    var followedHost: HostRef? { pairing.followedHost }
    var targetName: String { pairing.targetName }
    var targetRoutes: [URL] { pairing.targetRoutes }
    var fromLink: Bool { pairing.fromLink }

    /// The form is shown (editable) until a connect is under way.
    var showsForm: Bool { !pairing.isUnderway }

    /// Connect is offered on the form; in link mode only once the link parses (an expired-looking one too: the host
    /// decides).
    var canConnect: Bool {
        guard showsForm else { return false }
        return mode == .address || linkInput.preview != nil
    }

    /// Whether Connect is the default button (Return). Not for an opened link left as it arrived: anyone can send a
    /// `percolator://pair` URL, so connecting takes a click (#524, ADR 0007).
    var connectIsDefault: Bool { mode != .link || openedLink != linkText }

    /// The registered host a valid link is for (its pinned key), if any: connecting re-invites it.
    func knownHost(hosts: HostsStore) -> HostConnection? {
        guard let preview = linkInput.preview else { return nil }
        return HostPairing.knownHost(for: preview.link, hosts: hosts)
    }

    /// Opened from a `percolator://pair` URL (or any link): link mode with the text in place. Never connects; ignored
    /// while a connect is under way.
    func open(invitation text: String) {
        guard showsForm else { return }
        mode = .link
        linkText = text
        openedLink = text
        resetFailure()
    }

    var errorMessage: String? {
        if case .failed(let message) = phase { message } else { nil }
    }

    /// Validates, adds the host and follows its status. Returns the new connection (nil when invalid, refused by the
    /// registry, or a connect is already under way).
    @discardableResult
    func submit(hosts: HostsStore) -> HostConnection? {
        guard showsForm else { return nil }
        resetFailure()
        if mode == .link { return submitLink(hosts: hosts) }
        let parsed: HostForm.Parsed
        switch HostForm.validate(name: name, url: url, headers: headers, hosts: hosts, excluding: nil) {
        case .success(let value): parsed = value
        case .failure(let failure):
            formError = failure.message
            return nil
        }
        do {
            return try pairing.add(name: parsed.name, url: parsed.url, headers: parsed.headers, hosts: hosts)
        } catch {
            formError = ErrorMessage.text(for: error)
            return nil
        }
    }

    /// Try again after every route was unreachable: connects again from the first attempt.
    func retry(hosts: HostsStore) async {
        await pairing.retry(hosts: hosts)
    }

    /// The person cancelled (or the sheet closed): a host still pairing or connecting is removed; a connected one
    /// stays.
    func cancel(hosts: HostsStore) async {
        guard phase != .connected else { return }
        formError = nil
        await pairing.cancel(hosts: hosts)
    }

    /// What a status the sheet can't get past says (nil while it may still connect). `fromLink`: the host key came
    /// from an invitation link, so another key means another Mac answered.
    static func failure(_ status: RemoteHostStatus, name: String, fromLink: Bool = false) -> String? {
        HostPairing.failure(status, name: name, fromLink: fromLink, device: device)
    }

    /// What the sheet shows next to the pairing code: a check for the person, not proof of who answers (#162).
    static func codeCheck(code: String, host: String) -> String {
        HostPairing.codeCheck(code: code, host: host, device: device)
    }

    // MARK: Private

    private func resetFailure() {
        formError = nil
        pairing.clearFailure()
    }

    private func linkChanged() {
        linkInput = InvitationLinkInput.evaluate(linkText, now: now())
        guard let preview = linkInput.preview, preview.identity != namedLink else { return }
        namedLink = preview.identity
        name = preview.defaultName
        defaultedName = preview.defaultName
    }

    private func modeChanged() {
        switch mode {
        case .address:
            if let defaultedName, name == defaultedName { name = "" }
        case .link:
            if name.isEmpty, let preview = linkInput.preview {
                name = preview.defaultName
                defaultedName = preview.defaultName
            }
        }
    }

    /// Link mode: the link's host (named here, unless the link is for a host already added: that one is re-invited
    /// and keeps its name), followed like an address but with no code.
    private func submitLink(hosts: HostsStore) -> HostConnection? {
        let preview: InvitationPreview
        switch linkInput {
        case .valid(let value): preview = value
        case .invalid(let message):
            formError = message
            return nil
        case .empty:
            formError = Message.link
            return nil
        }
        // A known key re-invites that host, which keeps its own name; the link's name left as offered (or emptied) is
        // the host's to number and rename (#974). Only a new host's typed name is checked.
        var newName: String?
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty, typed != defaultedName, HostPairing.knownHost(for: preview.link, hosts: hosts) == nil {
            switch HostForm.validateName(name, hosts: hosts, excluding: nil) {
            case .success(let value): newName = value
            case .failure(let failure):
                formError = failure.message
                return nil
            }
        }
        do {
            return try pairing.add(link: preview.link, name: newName, hosts: hosts)
        } catch {
            formError = ErrorMessage.text(for: error)
            return nil
        }
    }
}

/// The Add Host and Edit Host forms' rules: a name no other host has (This Mac's included), a ws/wss URL, and
/// header rows with unique names (blank rows are ignored).
@MainActor
enum HostForm {
    struct Invalid: Error, Equatable { let message: String }

    struct Parsed: Equatable {
        let name: String
        let url: URL
        let headers: [String: String]
    }

    typealias Message = AddHostModel.Message

    /// `excluding` is the host being edited (its own name doesn't clash with itself).
    static func validate(
        name: String, url: String, headers: [AddHostModel.Header], hosts: HostsStore, excluding: HostRef?
    ) -> Result<Parsed, Invalid> {
        let checked = validateName(name, hosts: hosts, excluding: excluding)
        guard case .success(let name) = checked else {
            if case .failure(let failure) = checked { return .failure(failure) }
            return .failure(Invalid(message: Message.name))
        }
        let text = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = url.host(), !host.isEmpty else { return .failure(Invalid(message: Message.url)) }
        var fields: [String: String] = [:]
        var seen: Set<String> = []
        for header in headers {
            let headerName = header.name.trimmingCharacters(in: .whitespaces)
            if headerName.isEmpty, header.value.isEmpty { continue }
            guard !headerName.isEmpty else { return .failure(Invalid(message: Message.headerName)) }
            guard seen.insert(headerName.lowercased()).inserted else {
                return .failure(Invalid(message: Message.duplicateHeader))
            }
            fields[headerName] = header.value
        }
        return .success(Parsed(name: name, url: url, headers: fields))
    }

    /// A non-empty name no other host has (This Mac's included), trimmed.
    static func validateName(_ name: String, hosts: HostsStore, excluding: HostRef?) -> Result<String, Invalid> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(Invalid(message: Message.name)) }
        // Names key the host rows (`host-row-<name>`, `hosts-row-<name>`), so they stay unique, This Mac's included.
        let key = nameKey(name)
        if let local = hosts.local, key == nameKey(local.name) { return .failure(Invalid(message: Message.reservedName)) }
        guard !hosts.remotes.contains(where: { $0.ref != excluding && nameKey($0.name) == key }) else {
            return .failure(Invalid(message: Message.duplicateName))
        }
        return .success(name)
    }

    private static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// From an invitation link (its preview, then connects with no code) or an address (name, URL and optional headers →
/// the pairing code to compare with the host); closes once the host is connected (and selects it in the window it came
/// from). Reached from File > Add Host…, the host popover, Settings > Hosts (no window: `scene` nil, nothing to
/// select) and an opened `percolator://pair` URL (`SceneModel.addHostInvitation`: link mode, prefilled, never
/// connecting by itself).
struct AddHostSheet: View {
    let scene: SceneModel?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = AddHostModel()
    @State private var showsHeaders = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Add Host").font(.title2.weight(.semibold))
            if model.showsForm {
                Picker("Add from", selection: $model.mode) {
                    Text("Invitation link").tag(AddHostModel.Mode.link)
                    Text("Address").tag(AddHostModel.Mode.address)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityIdentifier("add-host-mode")
                switch model.mode {
                case .link: linkForm
                case .address: form
                }
            } else {
                progress
            }
            Label("End-to-end encrypted, on your network or VPN", systemImage: "lock.fill")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("add-host-e2ee")
            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.statusError)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-host-error")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { close() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("add-host-cancel")
                Button("Connect") { connect() }
                    .keyboardShortcut(model.connectIsDefault ? .defaultAction : nil)
                    .disabled(!model.canConnect)
                    .accessibilityIdentifier("add-host-connect")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 460)
        .onChange(of: model.phase) { _, phase in
            guard phase == .connected, let ref = model.connectedHost else { return }
            scene?.selectHost(ref)
            dismiss()
        }
        // An opened link (at presentation, or while the sheet is up): link mode with the text, never a connect.
        .onChange(of: scene?.addHostInvitation, initial: true) { _, text in
            guard let text else { return }
            model.open(invitation: text)
            scene?.addHostInvitation = nil
        }
        // Open from Settings (no window): an opened link comes here rather than to a second Add Host in a window.
        .onAppear { if scene == nil { app.detachedAddHostOpen = true } }
        .onChange(of: app.pendingInvitation, initial: true) {
            guard scene == nil, let text = app.takePendingInvitation() else { return }
            model.open(invitation: text)
        }
        .onDisappear {
            if scene == nil { app.detachedAddHostOpen = false }
            // Closed while pairing (Esc, the window closing): never leave a pending host behind.
            let hosts = app.hosts
            Task { await model.cancel(hosts: hosts) }
        }
    }

    private var linkForm: some View {
        Form {
            TextField("Link", text: $model.linkText, prompt: Text(verbatim: "\(PairingLink.currentScheme)://pair?…"))
                .accessibilityIdentifier("add-host-link")
            switch model.linkInput {
            case .empty:
                Text("Paste the link from Settings > Remote > Pair a Device… on the other Mac.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .invalid(let message):
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.statusError)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-host-link-error")
            case .valid(let preview):
                InvitationPreviewCard(preview: preview, known: model.knownHost(hosts: app.hosts)?.name, name: $model.name)
            }
        }
        .formStyle(.grouped)
    }

    private var form: some View {
        Form {
            TextField("Name", text: $model.name, prompt: Text("Studio"))
                .accessibilityIdentifier("add-host-name")
            TextField("URL", text: $model.url, prompt: Text(verbatim: "wss://studio.example.com"))
                .accessibilityIdentifier("add-host-url")
            DisclosureGroup("Headers", isExpanded: $showsHeaders) {
                ForEach(Array($model.headers.enumerated()), id: \.element.id) { index, $header in
                    HStack {
                        TextField("Name", text: $header.name, prompt: Text(verbatim: "CF-Access-Client-Id"))
                            .accessibilityIdentifier("add-host-header-name-\(index)")
                        SecureField("Value", text: $header.value)
                            .accessibilityIdentifier("add-host-header-value-\(index)")
                        Button("Remove", systemImage: "minus.circle") {
                            model.headers.removeAll { $0.id == header.id }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .accessibilityIdentifier("add-host-header-remove-\(index)")
                    }
                }
                Button("Add Header", systemImage: "plus") { model.headers.append(AddHostModel.Header()) }
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("add-host-header-add")
                Text("For a host behind Cloudflare Access: its service token headers. They are kept in the Keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .accessibilityIdentifier("add-host-headers")
        }
        .formStyle(.grouped)
    }

    @ViewBuilder
    private var progress: some View {
        let hostName = model.targetName
        VStack(spacing: Spacing.l) {
            switch model.phase {
            case .awaiting(let code):
                Text(verbatim: code)
                    .font(.system(.largeTitle, design: .monospaced).weight(.semibold))
                    .monospacedDigit()
                    .textSelection(.enabled)
                    .accessibilityIdentifier("add-host-code")
                    .accessibilityValue(code)
                Text(verbatim: AddHostModel.codeCheck(code: code, host: hostName))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                ProgressView().controlSize(.small)
            case .unreachable(let message):
                Image(systemName: "wifi.exclamationmark")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                Text(message)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-host-unreachable")
                Button("Try Again") { Task { await model.retry(hosts: app.hosts) } }
                    .accessibilityIdentifier("add-host-retry")
            default:
                ProgressView()
                Text("Connecting to \(hostName)…").foregroundStyle(.secondary)
                if model.fromLink {
                    Text("Checking host key · presenting invitation")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, Spacing.l)
    }

    private func connect() {
        if let connection = model.submit(hosts: app.hosts) {
            // Its scope now, so selecting it once connected shows it (not This Mac for a turn).
            app.hostAdded(connection)
        }
    }

    private func close() {
        let hosts = app.hosts
        Task {
            await model.cancel(hosts: hosts)
            dismiss()
        }
    }
}

/// What a parsed invitation link says, before anything connects: the host, how many addresses, and its key (from the
/// link, so there is no code to compare). `known`: the name of the host already added with that key (re-invited, so
/// its name stays).
private struct InvitationPreviewCard: View {
    let preview: InvitationPreview
    let known: String?
    @Binding var name: String

    var body: some View {
        Section {
            LabeledContent("Host") {
                Text(verbatim: preview.link.hostName ?? preview.defaultName)
                    .accessibilityIdentifier("add-host-preview-host")
            }
            LabeledContent("Addresses") {
                Text(verbatim: preview.addresses)
                    .accessibilityIdentifier("add-host-preview-addresses")
            }
            LabeledContent("Host key") {
                Text(verbatim: preview.fingerprint)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .accessibilityIdentifier("add-host-preview-key")
            }
            Text("The key comes from the link, so there's no code to check.")
                .font(.caption)
                .foregroundStyle(.secondary)
            if preview.looksExpired {
                Label("This invitation looks expired. Connecting will ask the host.", systemImage: "clock.badge.exclamationmark")
                    .font(.callout)
                    .foregroundStyle(.statusWaiting)
                    .accessibilityIdentifier("add-host-expired")
            }
            if let known {
                Text("This Mac already has this host as \(known). Connecting uses the new invitation; the name stays.")
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("add-host-known")
            } else {
                TextField("Name", text: $name, prompt: Text("Studio"))
                    .accessibilityIdentifier("add-host-name")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("add-host-preview")
    }
}
