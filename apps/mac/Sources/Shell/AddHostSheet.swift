import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The Add Host flow: a validated form → `HostsStore.addHost` → the host's pairing code while it waits for approval →
/// connected. A host added here that doesn't end up connected (refused, cancelled, the sheet closed) is removed again,
/// so a half-added host never lingers and Connect can try the same URL again.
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

    enum Phase: Equatable, Sendable {
        case form
        case connecting
        case awaiting(code: String)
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

        static func removalFailed(_ reason: String) -> String {
            String(localized: "The host could not be removed again: \(reason)")
        }
    }

    var name = ""
    var url = ""
    /// Optional headers (Cloudflare Access service tokens); rows left blank are ignored.
    var headers: [Header] = []
    private(set) var phase: Phase = .form
    /// The host this sheet added and is waiting on; nil once it connected or was removed again.
    private(set) var addedHost: HostRef?
    /// The host this sheet added once it connected.
    private(set) var connectedHost: HostRef?

    @ObservationIgnored private var watch: Task<Void, Never>?
    /// Notices the host leaving the registry while the sheet waits on it.
    @ObservationIgnored private var presence: Task<Void, Never>?
    /// Bumped by every submit and cancel: a status from an earlier attempt changes nothing.
    @ObservationIgnored private var attempt = 0

    /// The form is shown (editable) until a connect is under way.
    var showsForm: Bool {
        switch phase {
        case .form, .failed: true
        case .connecting, .awaiting, .connected: false
        }
    }

    var errorMessage: String? {
        if case .failed(let message) = phase { message } else { nil }
    }

    /// Validates, adds the host and follows its status. Returns the new connection (nil when invalid, refused by the
    /// registry, or a connect is already under way).
    @discardableResult
    func submit(hosts: HostsStore) -> HostConnection? {
        guard showsForm else { return nil }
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
            phase = .failed(UserMessage.text(for: error))
            return nil
        }
        attempt += 1
        addedHost = connection.ref
        phase = .connecting
        follow(connection, hosts: hosts, attempt: attempt)
        return connection
    }

    /// The person cancelled (or the sheet closed): a host still pairing or connecting is removed; a connected one
    /// stays.
    func cancel(hosts: HostsStore) async {
        guard phase != .connected else { return }
        attempt += 1
        stopWatching()
        phase = .form
        if let problem = await forget(hosts: hosts) { phase = .failed(Message.removalFailed(problem)) }
    }

    /// What a status the sheet can't get past says (nil while it may still connect).
    static func failure(_ status: RemoteHostStatus, name: String) -> String? {
        switch status {
        case .connecting, .awaitingPairing, .connected: nil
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
        case .invitationExpired: String(localized: "The invitation from \(name) has expired. Ask for a new one.")
        case .invitationUsed: String(localized: "The invitation from \(name) was already used. Ask for a new one.")
        case .invitationInvalid: String(localized: "\(name) didn't accept the invitation. Ask for a new one.")
        case .versionMismatch: String(localized: "\(name) runs another version of Percolator. Update it there first.")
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

    private func stopWatching() {
        watch?.cancel()
        watch = nil
        presence?.cancel()
        presence = nil
    }

    private func follow(_ connection: HostConnection, hosts: HostsStore, attempt: Int) {
        let name = connection.name
        presence = Task { [weak self] in
            for await present in Observations({ hosts.remotes.contains { $0.ref == connection.ref } }) where !present {
                guard let self, self.attempt == attempt, !Task.isCancelled, addedHost != nil else { return }
                stopWatching()
                addedHost = nil
                phase = .failed(Message.removed)
                return
            }
        }
        watch = Task { [weak self] in
            for await status in Observations({ connection.status }) {
                guard let self, self.attempt == attempt, !Task.isCancelled else { return }
                switch status {
                case .connecting: phase = .connecting
                case .awaitingPairing(let info): phase = .awaiting(code: info.code)
                case .connected:
                    // A duplicate host id doesn't stop the add: the sidebar warns about it (`host-id-conflict`).
                    connectedHost = addedHost
                    addedHost = nil
                    presence?.cancel()
                    presence = nil
                    phase = .connected
                    return
                default:
                    let reason = Self.failure(status, name: name) ?? ""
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
            return UserMessage.text(for: error)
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
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(Invalid(message: Message.name)) }
        // Names key the host rows (`host-row-<name>`, `hosts-row-<name>`), so they stay unique, This Mac's included.
        let key = nameKey(name)
        guard key != nameKey(hosts.local.name) else { return .failure(Invalid(message: Message.reservedName)) }
        guard !hosts.remotes.contains(where: { $0.ref != excluding && nameKey($0.name) == key }) else {
            return .failure(Invalid(message: Message.duplicateName))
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

    private static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

/// Name, URL and optional headers → the pairing code to compare with the host → closes once the host is connected
/// (and selects it in the window it came from). Reached from File > Add Host…, the host popover and Settings > Hosts
/// (no window: `scene` nil, nothing to select).
struct AddHostSheet: View {
    let scene: SceneModel?
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var model = AddHostModel()
    @State private var showsHeaders = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Add Host").font(.title2.weight(.semibold))
            if model.showsForm { form } else { progress }
            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.red)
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
                    .disabled(!model.showsForm)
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
        .onDisappear {
            // Closed while pairing (Esc, the window closing): never leave a pending host behind.
            let hosts = app.hosts
            Task { await model.cancel(hosts: hosts) }
        }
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
        let hostName = model.name.trimmingCharacters(in: .whitespacesAndNewlines)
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
            default:
                ProgressView()
                Text("Connecting to \(hostName)…").foregroundStyle(.secondary)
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
