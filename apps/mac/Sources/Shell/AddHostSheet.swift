import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Add Host flow, from an address or an invitation link.
/// - Address: a validated form → `HostsStore.addHost` → the host's pairing code while it waits for approval → connected.
/// - Invitation link: the link's preview (name, addresses, key) → `HostsStore.addHost(link:)` → connected, with no
///   code (the key comes from the link). Every route unreachable keeps the sheet open with Try again.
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
        static let removed = String(localized: "This host was removed.")
        static let link = String(localized: "Paste an invitation link.")

        static func unreachable(name: String, routes: String) -> String {
            String(localized: "Couldn't reach \(name). Tried \(routes). Are you on the same network or VPN?")
        }

        static func removalFailed(_ reason: String) -> String {
            String(localized: "The host could not be removed again: \(reason)")
        }
    }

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
    private(set) var phase: Phase = .form
    /// The host this sheet added and is waiting on; nil once it connected or was removed again.
    private(set) var addedHost: HostRef?
    /// The host this sheet added once it connected.
    private(set) var connectedHost: HostRef?
    /// The host the sheet is waiting on: `addedHost`, or the host a link re-invited (never removed here).
    private(set) var followedHost: HostRef?
    /// The host the sheet connects to, as its messages name it.
    private(set) var targetName = ""
    /// The host's routes, for the unreachable message.
    private(set) var targetRoutes: [URL] = []
    /// Whether the connect under way is from a link (its failures read differently).
    private(set) var fromLink = false
    /// The clock the link's (advisory) expiry is checked against; tests replace it.
    @ObservationIgnored var now: @Sendable () -> Date = Date.init
    /// The link the name was last defaulted from.
    @ObservationIgnored private var namedLink: Data?
    /// The name the link filled in (nil once none applies).
    @ObservationIgnored private var defaultedName: String?
    /// The host a link connect re-invited (there before this sheet): never removed here; its invitation is dropped on
    /// cancel.
    @ObservationIgnored private var reinvited: HostConnection?

    @ObservationIgnored private var watch: Task<Void, Never>?
    /// Notices the host leaving the registry while the sheet waits on it.
    @ObservationIgnored private var presence: Task<Void, Never>?
    /// Bumped by every submit and cancel: a status from an earlier attempt changes nothing.
    @ObservationIgnored private var attempt = 0

    /// The form is shown (editable) until a connect is under way.
    var showsForm: Bool {
        switch phase {
        case .form, .failed: true
        case .connecting, .awaiting, .unreachable, .connected: false
        }
    }

    /// Connect is offered on the form; in link mode only once the link parses (an expired-looking one too: the host
    /// decides).
    var canConnect: Bool {
        guard showsForm else { return false }
        return mode == .address || linkInput.preview != nil
    }

    /// The registered host a valid link is for (its pinned key), if any: connecting re-invites it.
    func knownHost(hosts: HostsStore) -> HostConnection? {
        guard let preview = linkInput.preview else { return nil }
        return Self.knownHost(for: preview.link, hosts: hosts)
    }

    /// Opened from a `percolator://pair` URL (or any link): link mode with the text in place. Never connects; ignored
    /// while a connect is under way.
    func open(invitation text: String) {
        guard showsForm else { return }
        mode = .link
        linkText = text
        phase = .form
    }

    var errorMessage: String? {
        if case .failed(let message) = phase { message } else { nil }
    }

    /// Validates, adds the host and follows its status. Returns the new connection (nil when invalid, refused by the
    /// registry, or a connect is already under way).
    @discardableResult
    func submit(hosts: HostsStore) -> HostConnection? {
        guard showsForm else { return nil }
        if mode == .link { return submitLink(hosts: hosts) }
        let parsed: HostForm.Parsed
        switch validated(hosts: hosts) {
        case .success(let value): parsed = value
        case .failure(let failure):
            phase = .failed(failure.message)
            return nil
        }
        let connection: HostConnection
        do {
            connection = try hosts.addHost(name: parsed.name, url: parsed.url, headers: parsed.headers)
        } catch {
            phase = .failed(ErrorMessage.text(for: error))
            return nil
        }
        attempt += 1
        addedHost = connection.ref
        followedHost = connection.ref
        targetName = parsed.name
        targetRoutes = [parsed.url]
        fromLink = false
        phase = .connecting
        follow(connection, hosts: hosts, attempt: attempt)
        return connection
    }

    /// Try again after every route was unreachable: connects again from the first attempt.
    func retry(hosts: HostsStore) async {
        guard case .unreachable = phase, let ref = followedHost else { return }
        phase = .connecting
        await hosts.reconnect(ref)
    }

    /// The person cancelled (or the sheet closed): a host still pairing or connecting is removed; a connected one
    /// stays.
    func cancel(hosts: HostsStore) async {
        guard phase != .connected else { return }
        attempt += 1
        stopWatching()
        followedHost = nil
        // A re-invite the person gave up on: its token goes (the host stays, pairing the ordinary way if it must).
        reinvited?.discardInvitation()
        reinvited = nil
        phase = .form
        if let problem = await forget(hosts: hosts) { phase = .failed(Message.removalFailed(problem)) }
    }

    /// What a status the sheet can't get past says (nil while it may still connect). `fromLink`: the host key came
    /// from an invitation link, so another key means another Mac answered.
    static func failure(_ status: RemoteHostStatus, name: String, fromLink: Bool = false) -> String? {
        switch status {
        case .connecting, .awaitingPairing, .connected: nil
        case .hostKeyChanged where fromLink:
            String(localized: """
                Wrong Mac answered. Its key doesn't match this invitation, so nothing was sent. \
                You might be on an untrusted network.
                """)
        case .pairingDenied: String(localized: "\(name) declined this Mac.")
        case .pairingExpired: String(localized: "Nobody approved on \(name) in time.")
        case .pairingCodeMismatch:
            String(localized: """
                The code \(name) reported isn't the one this Mac showed: someone may be in the middle. \
                Nothing was trusted.
                """)
        case .hostKeyChanged:
            String(localized: "\(name) presented another key than the one this Mac trusts. Nothing was trusted.")
        case .notAuthorized: String(localized: "\(name) refused this Mac.")
        case .invitationExpired:
            String(localized: "Invitation expired. Ask for a new one on \(name) (Settings > Devices > Pair a device).")
        case .invitationUsed:
            String(localized: """
                Already used. If that wasn't you, someone else paired with it. \
                Revoke the new device in Settings > Devices on \(name).
                """)
        case .invitationInvalid:
            String(localized: """
                \(name) didn't accept this invitation: it was cancelled or replaced. \
                Ask for a new one (Settings > Devices > Pair a device).
                """)
        case .versionMismatch: String(localized: "\(name) runs another version of Percolator. Update it there first.")
        // Only a client with a key record (iOS) reports it.
        case .deviceKeyUnusable: String(localized: "This Mac's pairing key can't be read.")
        }
    }

    /// What the sheet shows next to the pairing code: a check for the person, not proof of who answers (#162).
    static func codeCheck(code: String, host: String) -> String {
        String(localized: """
            Check that \(code) is also shown on \(host), and approve there only if you recognise this Mac. \
            The code is a check, not a guarantee.
            """)
    }

    // MARK: Private

    private func validated(hosts: HostsStore) -> Result<HostForm.Parsed, HostForm.Invalid> {
        HostForm.validate(name: name, url: url, headers: headers, hosts: hosts, excluding: nil)
    }

    private static func knownHost(for link: PairingLink, hosts: HostsStore) -> HostConnection? {
        let key = link.hostKey.base64EncodedString()
        return hosts.remotes.first { $0.remote?.pinnedHostKey == key }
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
            phase = .failed(message)
            return nil
        case .empty:
            phase = .failed(Message.link)
            return nil
        }
        // A known key re-invites that host, which keeps its own name: only a new host's name is checked.
        var newName: String?
        if Self.knownHost(for: preview.link, hosts: hosts) == nil {
            switch HostForm.validateName(name, hosts: hosts, excluding: nil) {
            case .success(let value): newName = value
            case .failure(let failure):
                phase = .failed(failure.message)
                return nil
            }
        }
        // Whether this sheet added the host is what the registry says around the add: a host that was there before
        // (re-invited) is never removed here.
        let before = Set(hosts.remotes.map(\.ref))
        let connection: HostConnection
        do {
            connection = try hosts.addHost(link: preview.link, name: newName)
        } catch {
            phase = .failed(ErrorMessage.text(for: error))
            return nil
        }
        let isNew = !before.contains(connection.ref)
        // A re-invite replaces the host's store on its lifecycle chain: until then the status is the old store's,
        // which may be a failure this invitation will get past.
        let staleStore = isNew ? nil : connection.store
        attempt += 1
        addedHost = isNew ? connection.ref : nil
        reinvited = isNew ? nil : connection
        followedHost = connection.ref
        targetName = connection.name
        targetRoutes = connection.remote?.routes ?? preview.link.urls.compactMap { URL(string: $0) }
        fromLink = true
        phase = .connecting
        follow(connection, hosts: hosts, attempt: attempt, staleStore: staleStore)
        return connection
    }

    /// The store's own state says where the host stands (not the connector's last report).
    private static func storeDecided(_ store: DaemonStore) -> Bool {
        switch store.connection {
        case .connected, .blocked, .versionMismatch, .stopped: true
        case .connecting, .reconnecting: false
        }
    }

    /// No route answered (the store is backing off before its next try), while the host may still connect.
    private static func isUnreachable(_ connection: HostConnection) -> Bool {
        guard connection.status == .connecting, case .reconnecting(let attempt) = connection.store.connection else { return false }
        return attempt > 0
    }

    private func stopWatching() {
        watch?.cancel()
        watch = nil
        presence?.cancel()
        presence = nil
    }

    /// `staleStore`: the store a re-invite replaces; nothing is read from it. The new store's own verdicts (connected,
    /// blocked, version mismatch) count at once; while it is still connecting the status is the connector's last
    /// report, which may be the old connector's until the new one's first `.connecting` arrives.
    private func follow(_ connection: HostConnection, hosts: HostsStore, attempt: Int, staleStore: DaemonStore? = nil) {
        let name = connection.name
        let fromLink = fromLink
        let routes = InvitationPreview.routeList(targetRoutes)
        presence = Task { [weak self] in
            for await present in Observations({ hosts.remotes.contains { $0.ref == connection.ref } }) where !present {
                guard let self, self.attempt == attempt, !Task.isCancelled, followedHost != nil else { return }
                stopWatching()
                addedHost = nil
                followedHost = nil
                reinvited = nil
                phase = .failed(Message.removed)
                return
            }
        }
        watch = Task { [weak self] in
            // Only a link connect reads "unreachable": an address connect stays as it always was.
            var settled = staleStore == nil
            for await (status, unreachable, stale, decided) in Observations({
                (
                    connection.status, fromLink && Self.isUnreachable(connection), connection.store === staleStore,
                    Self.storeDecided(connection.store)
                )
            }) {
                guard let self, self.attempt == attempt, !Task.isCancelled else { return }
                if stale { continue }
                if !settled {
                    guard decided || status == .connecting else { continue }
                    settled = true
                }
                switch status {
                case .connecting:
                    phase = unreachable ? .unreachable(Message.unreachable(name: name, routes: routes)) : .connecting
                case .awaitingPairing(let info): phase = .awaiting(code: info.code)
                case .connected:
                    // A duplicate host id doesn't stop the add: the sidebar warns about it (`host-id-conflict`).
                    connectedHost = followedHost
                    addedHost = nil
                    followedHost = nil
                    reinvited = nil
                    presence?.cancel()
                    presence = nil
                    phase = .connected
                    return
                default:
                    let reason = Self.failure(status, name: name, fromLink: fromLink) ?? ""
                    followedHost = nil
                    reinvited = nil
                    phase = .failed(reason)
                    presence?.cancel()
                    if let problem = await forget(hosts: hosts), self.attempt == attempt {
                        phase = .failed("\(reason) \(Message.removalFailed(problem))")
                    }
                    return
                }
            }
        }
    }

    /// Removes the host this sheet added, if it is still waiting on it. Returns why it couldn't (nil when it is gone;
    /// a host already removed elsewhere is gone too).
    private func forget(hosts: HostsStore) async -> String? {
        guard case .remote(let id)? = addedHost else { return nil }
        addedHost = nil
        do { try await hosts.removeHost(id) } catch HostRegistryError.unknownHost {
            return nil
        } catch {
            return ErrorMessage.text(for: error)
        }
        return nil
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
                    .keyboardShortcut(.defaultAction)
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
                Text("Paste the link from Settings > Devices > Pair a device on the other Mac.")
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
