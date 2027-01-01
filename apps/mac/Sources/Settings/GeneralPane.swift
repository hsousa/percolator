import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings > General: preferences of this Mac client (kept in its `UserDefaults`, never sent to a daemon), led by This
/// Mac's Full Disk Access notice while its daemon lacks it (#964).
struct GeneralPane: View {
    @Environment(AppModel.self) private var app
    /// Absent in previews; offers betas only in a build with an updater and a beta feed (#1274).
    @Environment(Updater.self) private var updater: Updater?
    @AppStorage(UpdateChannel.storageKey) private var receivesBetaUpdates = false
    @AppStorage(ProviderBadgeMode.storageKey) private var providerBadgeMode = ProviderBadgeMode.default.rawValue
    @AppStorage(LinkOpenMode.storageKey) private var linkOpenMode = LinkOpenMode.default.rawValue
    @AppStorage(TerminalFontSetting.familyKey) private var terminalFontFamily = ""
    @AppStorage(TerminalFontSetting.sizeKey) private var terminalFontSize = TerminalFontSetting.defaultSize
    @AppStorage(ImageSizeSetting.storageKey) private var imageSize = ImageSizePreset.standard.rawValue
    @AppStorage(PreviewTextOptions.wrapDefaultKey) private var previewWrapLines = PreviewTextOptions.wrapDefault
    /// Read once per pane: enumerating fonts is not free.
    @State private var installedFamilies = TerminalFontFamilyChoices.installedMonospacedFamilies()

    /// The stored string read as a mode, so an unreadable one shows the default.
    private var mode: Binding<String> {
        Binding(get: { ProviderBadgeMode(stored: providerBadgeMode).rawValue }, set: { providerBadgeMode = $0 })
    }

    /// The stored string read as a link mode (#256), so an unreadable one shows the default.
    private var linkMode: Binding<String> {
        Binding(get: { LinkOpenMode(stored: linkOpenMode).rawValue }, set: { linkOpenMode = $0 })
    }

    /// The stored size clamped into the supported range, so a hand-edited value shows a usable one.
    private var fontSize: Binding<Double> {
        Binding(
            get: { TerminalFontSetting(storedFamily: nil, storedSize: terminalFontSize).size },
            set: { terminalFontSize = $0 }
        )
    }

    /// The stored string read as a preset (#271), so an unreadable one shows the default.
    private var imageSizeBinding: Binding<String> {
        Binding(get: { ImageSizeSetting.preset(stored: imageSize).rawValue }, set: { imageSize = $0 })
    }

    private var fontFamily: Binding<String> {
        Binding(
            get: { TerminalFontSetting(storedFamily: terminalFontFamily, storedSize: nil).family ?? "" },
            set: { terminalFontFamily = $0 }
        )
    }

    /// This Mac's daemon only: the permission is granted to this app; a remote host's shows in Settings > Hosts.
    private var fullDiskAccessNotice: FullDiskAccessNotice? {
        let isConnected = if case .connected = app.store.connection { true } else { false }
        return FullDiskAccessNotice.make(
            fullDiskAccess: app.store.fullDiskAccess, isConnected: isConnected, hostName: String(localized: "this Mac"),
            appName: FullDiskAccessNotice.thisAppName
        )
    }

    private func fullDiskAccessSection(_ notice: FullDiskAccessNotice) -> some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.s) {
                Label(notice.title, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.statusWaiting)
                Text(notice.steps)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Open Full Disk Access Settings") { NSWorkspace.shared.open(FullDiskAccessNotice.settingsURL) }
                        .accessibilityIdentifier("general-fda-open")
                    Button("Check Again") {
                        let store = app.store
                        Task { await store.checkFullDiskAccess() }
                    }
                    .accessibilityIdentifier("general-fda-recheck")
                }
            }
            .padding(.vertical, Spacing.xs)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("general-fda")
        } header: {
            Text("This Mac")
        }
    }

    private func betaUpdatesSection(_ updater: Updater) -> some View {
        Section {
            Toggle("Get beta updates", isOn: $receivesBetaUpdates)
                .accessibilityIdentifier("settings-beta-updates")
                .onChange(of: receivesBetaUpdates) { updater.betaChannelChanged() }
        } footer: {
            Text("""
                Beta builds of the next version, before its release. Turning this off keeps the beta you have until \
                the release that follows it. This setting stays on this Mac.
                """)
        }
    }

    var body: some View {
        Form {
            if let notice = fullDiskAccessNotice { fullDiskAccessSection(notice) }
            if let updater, updater.offersBetaUpdates { betaUpdatesSection(updater) }
            Section {
                Picker("Provider badge", selection: mode) {
                    Text("Always").tag(ProviderBadgeMode.always.rawValue)
                    Text("When different from the project default").tag(ProviderBadgeMode.different.rawValue)
                    Text("Never").tag(ProviderBadgeMode.never.rawValue)
                }
                .accessibilityIdentifier("settings-provider-badge")
            } footer: {
                Text("Whether a session's row in the sidebar names the provider that runs its agent.")
            }
            Section {
                Picker("Open links in", selection: linkMode) {
                    Text("Session browser").tag(LinkOpenMode.sessionBrowser.rawValue)
                    Text("System browser").tag(LinkOpenMode.systemBrowser.rawValue)
                }
                .accessibilityIdentifier("settings-link-open-mode")
            } footer: {
                Text("""
                    A click on a link in a transcript, or a ⌘-click on one in a terminal, opens it in the chosen browser; \
                    ⌘-click in a transcript opens it in the other one. This setting stays on this Mac.
                    """)
            }
            IssueExtensionSection(extensions: app.issueExtensions)
            Section {
                Picker("Font", selection: fontFamily) {
                    ForEach(TerminalFontFamilyChoices(families: installedFamilies, stored: terminalFontFamily).choices) {
                        Text($0.title).tag($0.id)
                    }
                }
                .accessibilityIdentifier("settings-terminal-font-family")
                LabeledContent("Size") {
                    HStack(spacing: Spacing.s) {
                        Text("\(Int(fontSize.wrappedValue)) pt")
                            .monospacedDigit()
                            .id(fontSize.wrappedValue)
                        Stepper(value: fontSize, in: TerminalFontSetting.sizeRange, step: 1) {
                            Text("Size")
                        }
                        .labelsHidden()
                        .accessibilityIdentifier("settings-terminal-font-size")
                        .accessibilityValue(Text("\(Int(fontSize.wrappedValue)) pt"))
                    }
                }
            } header: {
                Text("Terminal font")
            } footer: {
                Text("Nerd Font and Powerline glyphs render without installing a patched font. This setting stays on this Mac.")
            }
            Section {
                Toggle("Wrap lines", isOn: $previewWrapLines)
                    .accessibilityIdentifier("settings-preview-wrap")
            } header: {
                Text("Text previews")
            } footer: {
                Text("Whether file previews wrap long lines. A tab whose Wrap Lines you switch keeps its own choice. This setting stays on this Mac.")
            }
            Section {
                Picker("Send images at", selection: imageSizeBinding) {
                    ForEach(ImageSizeChoices.all, id: \.preset) { Text(verbatim: $0.title).tag($0.preset.rawValue) }
                }
                .accessibilityIdentifier("settings-image-size")
            } header: {
                Text("Attachments")
            } footer: {
                Text("""
                    Attached images are resized to fit before they upload; each one's size can be changed from its \
                    menu in the composer. A project can set its own size. This setting stays on this Mac.
                    """)
            }
        }
        .formStyle(.grouped)
        .task {
            app.issueExtensions.refresh()
            await app.store.checkFullDiskAccess()
        }
    }
}
