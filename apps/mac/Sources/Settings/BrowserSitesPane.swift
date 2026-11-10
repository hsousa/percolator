import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > Browser sites for the picked host (#321): per project, the sites the agent's browser tools may act on
/// (Allowed) or never may (Blocked), with Revoke (it asks again next time) and Clear cookies and storage.
struct BrowserSitesPane: View {
    let host: HostScope
    @Environment(AppModel.self) private var app
    @Environment(\.hostPaneReadOnly) private var readOnly
    @State private var model: BrowserSitesPaneModel
    @State private var confirmingClear: String?

    init(host: HostScope) {
        self.host = host
        let store = host.store
        _model = State(initialValue: BrowserSitesPaneModel(
            remembered: nil,
            load: { try await store.browserSiteGrantList(project: $0) },
            revoke: { try await store.revokeBrowserSite(project: $0, site: $1) },
            clear: { try await store.clearBrowserSiteData(project: $0, site: $1) }
        ))
    }

    /// Reload triggers: the project, the link (a reconnect) and the pending list (an answered prompt writes a grant).
    private struct LoadKey: Equatable {
        let project: String?
        let link: Int
        let pending: [String]
    }

    var body: some View {
        let store = host.store
        let choices = store.projects.map { BrowserSitesPaneModel.ProjectChoice(name: $0.name, path: $0.path) }
        Group {
            if case .loading = model.phase, model.selected != nil, model.grants.isEmpty {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("browser-sites-loading")
            } else {
                form(choices)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-sites-pane")
        .task(id: choices) {
            // Seeded from the remembered pick once the projects are known.
            if model.selected == nil, let path = app.browserSitesProject[host.ref] { model.select(path) }
            model.update(projects: choices)
        }
        .task(id: LoadKey(project: model.selected, link: store.linkGeneration, pending: store.pendingBrowserApprovals.map(\.id))) {
            await model.reload()
        }
        .onChange(of: model.selected) { _, path in
            if let path { app.browserSitesProject[host.ref] = path }
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("OK") {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private func form(_ choices: [BrowserSitesPaneModel.ProjectChoice]) -> some View {
        Form {
            if choices.isEmpty {
                Section {
                    Text("No projects yet.")
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("browser-sites-no-projects")
                }
            } else {
                if model.showsUnsavedNotice {
                    Section {
                        Label {
                            Text(verbatim: BrowserSitesPaneModel.unsavedNotice)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.statusWaiting)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("browser-sites-unsaved-notice")
                    }
                }
                Section {
                    Picker("Project", selection: Binding(get: { model.selected }, set: { model.select($0) })) {
                        ForEach(choices) { Text(verbatim: $0.name).tag(Optional($0.path)) }
                    }
                    .accessibilityIdentifier("browser-sites-project-picker")
                }
                Section {
                    sites
                } header: {
                    Text("Sites")
                } footer: {
                    Text(verbatim: BrowserSitesPaneModel.consentLine)
                        .accessibilityIdentifier("browser-sites-footer")
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var sites: some View {
        if case .failed(let message) = model.phase {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text(verbatim: message)
                    .foregroundStyle(.statusError)
                    .accessibilityIdentifier("browser-sites-error")
                Button("Try Again") { Task { await model.reload() } }
                    .accessibilityIdentifier("browser-sites-retry")
            }
        } else if model.grants.isEmpty {
            Text("No sites yet. The agent asks the first time it uses one.")
                .foregroundStyle(.secondary)
                .accessibilityIdentifier("browser-sites-empty")
        } else {
            ForEach(model.grants, id: \.site) { grant in row(grant) }
        }
    }

    private func row(_ grant: BrowserSiteGrant) -> some View {
        let site = grant.site
        let working = model.busy.contains(site)
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack {
                Text(verbatim: site).font(.body.weight(.medium))
                Text(verbatim: BrowserSitesPaneModel.decisionText(grant.decision))
                    .foregroundStyle(grant.decision == .allow ? AnyShapeStyle(.secondary) : AnyShapeStyle(.statusError))
                    .accessibilityIdentifier("browser-site-\(site)-decision")
                Spacer()
                if BrowserSitesPaneModel.canClear(site) {
                    Button(BrowserSitesPaneModel.clearTitle) { confirmingClear = site }
                        .help(BrowserSitesPaneModel.clearHelp(for: site))
                        .disabled(readOnly || working || model.isClearing)
                        .accessibilityIdentifier("browser-site-\(site)-clear")
                }
                Button("Revoke", role: .destructive) { Task { await model.revoke(site) } }
                    .help("Forget this decision; the agent asks again next time.")
                    .disabled(readOnly || working)
                    .accessibilityIdentifier("browser-site-\(site)-revoke")
            }
            switch model.clearOutcomes[site] {
            case .cleared:
                Text("Cookies and storage cleared.").font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("browser-site-\(site)-cleared")
            case .failed(let message):
                Text(verbatim: message).font(.caption).foregroundStyle(.statusError)
                    .accessibilityIdentifier("browser-site-\(site)-clear-error")
            case nil:
                EmptyView()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("browser-site-\(site)")
        .confirmationDialog(
            "Clear cookies and storage for \(site)?", isPresented: Binding(
                get: { confirmingClear == site }, set: { if !$0 && confirmingClear == site { confirmingClear = nil } }
            )
        ) {
            Button(BrowserSitesPaneModel.clearTitle, role: .destructive) {
                confirmingClear = nil
                Task { await model.clearData(site) }
            }
            .accessibilityIdentifier("browser-site-clear-confirm")
            Button("Cancel", role: .cancel) { confirmingClear = nil }
        } message: {
            Text(verbatim: BrowserSitesPaneModel.clearHelp(for: site))
        }
    }
}
