import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Edits a remote host's name, URL and header secrets with the Add Host rules (`HostForm`), then
/// `HostsStore.updateHost`.
/// An emptied name follows what the host calls itself again (#974).
/// Only what changed is sent: an unedited name isn't (a rename from the host meanwhile stays), unchanged headers aren't rewritten (no reconnect), an unedited URL isn't sent (the
/// connector is kept, and routes that changed since the sheet opened are left as they are).
@MainActor @Observable
final class HostEditModel {
    enum Message {
        static let headersUnreadable = String(localized: """
            This host's saved headers couldn't be read from the Keychain. Add them again to replace them; \
            otherwise they are left as they are.
            """)
    }

    let ref: HostRef
    var name: String
    var url: String
    /// What the host calls itself, as last reported (the Name field's prompt); nil when it never said.
    let hostName: String?
    @ObservationIgnored private let prefilledName: String
    var headers: [AddHostModel.Header]
    /// Quarantine files saved from this host (#536): this Mac's `FileQuarantineSetting`, written by a successful Save.
    var quarantinesFiles: Bool
    @ObservationIgnored private let defaults: UserDefaults
    /// Why the headers start empty although the host has some (nil when they were read).
    let headersNote: String?
    private(set) var errorMessage: String?
    private(set) var isSaving = false
    /// The saved headers as loaded; nil when they couldn't be read.
    @ObservationIgnored private let savedHeaders: [String: String]?
    /// The first route as prefilled: sent back only when the person changed it (the routes may have changed since,
    /// as when the host advertised others, and writing a stale one back would move the host).
    @ObservationIgnored private let prefilledURL: URL?

    init(connection: HostConnection, registry: HostRegistry, defaults: UserDefaults = .standard) {
        ref = connection.ref
        self.defaults = defaults
        quarantinesFiles = FileQuarantineSetting.isOn(for: connection.remote?.id ?? "", defaults: defaults)
        name = connection.name
        prefilledName = connection.name
        hostName = connection.remote?.reportedName
        url = connection.remote?.url.absoluteString ?? ""
        prefilledURL = connection.remote?.url
        let id = connection.remote?.id ?? ""
        let loaded = try? registry.headers(for: id)
        savedHeaders = loaded
        headers = (loaded ?? [:]).sorted { $0.key < $1.key }.map { AddHostModel.Header(name: $0.key, value: $0.value) }
        headersNote = loaded == nil ? Message.headersUnreadable : nil
    }

    /// Validates and saves. Returns whether it saved (the sheet then closes); otherwise `errorMessage` says why.
    func save(hosts: HostsStore) async -> Bool {
        guard !isSaving, case .remote(let id) = ref else { return false }
        let parsed: HostForm.Parsed
        let followsHost = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let keepsName = followsHost || name == prefilledName
        let checkedName = keepsName ? hosts.connection(for: ref)?.name ?? prefilledName : name
        switch HostForm.validate(name: checkedName, url: url, headers: headers, hosts: hosts, excluding: ref) {
        case .success(let value): parsed = value
        case .failure(let invalid):
            errorMessage = invalid.message
            return false
        }
        // Headers that couldn't be read are only replaced when the person entered some.
        let newHeaders: [String: String]? = switch savedHeaders {
        case let saved?: parsed.headers == saved ? nil : parsed.headers
        case nil: parsed.headers.isEmpty ? nil : parsed.headers
        }
        isSaving = true
        defer { isSaving = false }
        do {
            let newURL = parsed.url == prefilledURL ? nil : parsed.url
            try await hosts.updateHost(
                id, name: keepsName ? nil : parsed.name, url: newURL, headers: newHeaders, followHostName: followsHost
            )
        } catch {
            errorMessage = ErrorMessage.text(for: error)
            return false
        }
        FileQuarantineSetting.set(quarantinesFiles, for: id, defaults: defaults)
        errorMessage = nil
        return true
    }
}

/// Settings > Hosts' Edit…: name, URL and optional headers; errors stay in the sheet.
struct HostEditSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// Built once by the caller (it reads the Keychain), not per body evaluation.
    @Bindable var model: HostEditModel
    @State private var showsHeaders: Bool

    init(model: HostEditModel) {
        self.model = model
        _showsHeaders = State(initialValue: !model.headers.isEmpty || model.headersNote != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Edit Host").font(.title2.weight(.semibold))
            Form {
                TextField("Name", text: $model.name, prompt: model.hostName.map { Text(verbatim: $0) } ?? Text("The host's own name"))
                    .accessibilityIdentifier("hosts-edit-name")
                TextField("URL", text: $model.url, prompt: Text(verbatim: "wss://studio.example.com"))
                    .accessibilityIdentifier("hosts-edit-url")
                DisclosureGroup("Headers", isExpanded: $showsHeaders) { headerRows }
                    .accessibilityIdentifier("hosts-edit-headers")
                Toggle(isOn: $model.quarantinesFiles) {
                    Text("Quarantine files saved from this host")
                }
                .accessibilityIdentifier("hosts-edit-quarantine")
                .settingDetail("macOS checks apps and scripts saved from it before they first open, like downloads.")
            }
            .formStyle(.grouped)
            .disabled(model.isSaving)
            if let message = model.errorMessage {
                Text(message)
                    .foregroundStyle(.statusError)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("hosts-edit-error")
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("hosts-edit-cancel")
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.isSaving)
                    .accessibilityIdentifier("hosts-edit-save")
            }
        }
        .padding(Spacing.xl)
        .frame(width: 460)
    }

    @ViewBuilder
    private var headerRows: some View {
        if let note = model.headersNote {
            Text(note).font(.caption).foregroundStyle(.statusWaiting).fixedSize(horizontal: false, vertical: true)
        }
        ForEach(Array($model.headers.enumerated()), id: \.element.id) { index, $header in
            HStack {
                TextField("Name", text: $header.name, prompt: Text(verbatim: "CF-Access-Client-Id"))
                    .accessibilityIdentifier("hosts-edit-header-name-\(index)")
                SecureField("Value", text: $header.value)
                    .accessibilityIdentifier("hosts-edit-header-value-\(index)")
                Button("Remove", systemImage: "minus.circle") {
                    model.headers.removeAll { $0.id == header.id }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("hosts-edit-header-remove-\(index)")
            }
        }
        Button("Add Header", systemImage: "plus") { model.headers.append(AddHostModel.Header()) }
            .buttonStyle(.borderless)
            .accessibilityIdentifier("hosts-edit-header-add")
        Text("For a host behind Cloudflare Access: its service token headers. They are kept in the Keychain.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func save() {
        let hosts = app.hosts
        Task {
            if await model.save(hosts: hosts) { dismiss() }
        }
    }
}
