import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Chooses where a cloned or new project goes (#1725): the host's folders over the path, which can be typed, and where the
/// project would be. Draws `LocationPickerModel`. Both palettes push it as a step (`LocationPickerPage`); over
/// anything else it is a sheet (`LocationPickerSheet`).
public struct LocationPickerView: View {
    @Bindable var model: LocationPickerModel
    /// Opens the host's privacy pane (This Mac only), offered when a folder can't be read.
    let openPrivacySettings: (@MainActor () -> Void)?
    /// Choose was pressed: runs `LocationPickerModel.choose` and leaves when it says yes.
    let choose: @MainActor () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(model: LocationPickerModel, openPrivacySettings: (@MainActor () -> Void)? = nil, choose: @escaping @MainActor () -> Void) {
        self.model = model
        self.openPrivacySettings = openPrivacySettings
        self.choose = choose
    }

    public var body: some View {
        VStack(spacing: 0) {
            HostBrowserPane(
                browser: model.browser, hostName: model.hostName, idPrefix: "location-picker",
                openPrivacySettings: model.isLocal ? openPrivacySettings : nil)
            Divider()
            footer
        }
        .task { await model.start() }
    }

    private var footer: some View {
        let status = LocationPickerText.status(of: model)
        return VStack(alignment: .leading, spacing: Spacing.s) {
            FolderRiskNote(risk: model.risk, accessibilityID: "location-picker-risk")
            TextField(paletteText("Folder"), text: $model.pathText, prompt: Text(verbatim: "~/Code"))
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .onSubmit { choose() }
                #endif
                .accessibilityIdentifier("location-picker-path")
            HStack(spacing: Spacing.m) {
                if let status {
                    Text(verbatim: status.text)
                        .foregroundStyle(status.isProblem ? AnyShapeStyle(.statusError) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .accessibilityIdentifier("location-picker-status")
                        .transition(.opacity)
                }
                Spacer()
                Button(paletteText("Choose")) { choose() }
                    .disabled(!model.canChoose)
                    .accessibilityIdentifier("location-picker-choose")
            }
            .frame(minHeight: 24)
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: status)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: model.risk)
    }
}

/// The location picker as a sheet, where there is no palette (over a chat). Choosing closes it; so does Cancel, changing nothing.
public struct LocationPickerSheet: View {
    let model: LocationPickerModel
    let openPrivacySettings: (@MainActor () -> Void)?
    @Environment(\.dismiss) private var dismiss

    public init(model: LocationPickerModel, openPrivacySettings: (@MainActor () -> Void)? = nil) {
        self.model = model
        self.openPrivacySettings = openPrivacySettings
    }

    public var body: some View {
        NavigationStack {
            LocationPickerView(model: model, openPrivacySettings: openPrivacySettings) {
                Task { await model.choose { dismiss() } }
            }
            .navigationTitle(paletteText("Choose Location"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(paletteText("Cancel"), role: .cancel) { dismiss() }
                        .accessibilityIdentifier("location-picker-cancel")
                }
            }
        }
        #if os(macOS)
        // A sheet there takes its content's size, and a list has none.
        .frame(minWidth: 520, minHeight: 440)
        #endif
    }
}

/// The location picker as a palette step: pushed over the form (`PaletteModel.pushPage`), which Back returns to as it was.
public enum LocationPickerPage {
    @MainActor public static func make(_ picker: LocationPickerModel) -> PalettePage {
        PalettePage(id: "location-picker", title: paletteText("Choose Location"), content: .location(picker))
    }
}
