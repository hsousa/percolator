import PercolatorProtocol
import SwiftUI

/// Display names for the controls' wire values (the daemon's strings stay the tags).
enum SimulatorControlsText {
    static func contentSize(_ value: String) -> String {
        switch value {
        case "extra-small": String(localized: "Extra Small", bundle: #bundle)
        case "small": String(localized: "Small", bundle: #bundle)
        case "medium": String(localized: "Medium", bundle: #bundle)
        case "large": String(localized: "Large (Default)", bundle: #bundle)
        case "extra-large": String(localized: "Extra Large", bundle: #bundle)
        case "extra-extra-large": String(localized: "Extra Extra Large", bundle: #bundle)
        case "extra-extra-extra-large": String(localized: "Extra Extra Extra Large", bundle: #bundle)
        case "accessibility-medium": String(localized: "Accessibility Medium", bundle: #bundle)
        case "accessibility-large": String(localized: "Accessibility Large", bundle: #bundle)
        case "accessibility-extra-large": String(localized: "Accessibility Extra Large", bundle: #bundle)
        case "accessibility-extra-extra-large": String(localized: "Accessibility Extra Extra Large", bundle: #bundle)
        case "accessibility-extra-extra-extra-large": String(localized: "Accessibility Extra Extra Extra Large", bundle: #bundle)
        default: value
        }
    }

    static func colorFilter(_ value: String) -> String {
        switch value {
        case "none": String(localized: "None", bundle: #bundle)
        case "grayscale": String(localized: "Grayscale", bundle: #bundle)
        case "protanopia": String(localized: "Red/Green (Protanopia)", bundle: #bundle)
        case "deuteranopia": String(localized: "Green/Red (Deuteranopia)", bundle: #bundle)
        case "tritanopia": String(localized: "Blue/Yellow (Tritanopia)", bundle: #bundle)
        default: value
        }
    }
}

/// The controls panel (docked or a sheet; the surface places it). Every control shows the daemon's read-back value
/// (`values`; nil = no selection) and only sends `actions.control`: it never keeps a value the daemon didn't echo (the
/// next pushed state moves it). The location field's text is the person's typing, not a setting.
struct SimulatorControlsPanel: View {
    let model: SimulatorControlsModel
    let values: SimulatorSettingValues
    let actions: SimulatorSurfaceActions
    let onClose: @MainActor () -> Void
    @State private var locationText = ""

    init(model: SimulatorControlsModel, values: SimulatorSettingValues, actions: SimulatorSurfaceActions,
         onClose: @escaping @MainActor () -> Void) {
        self.model = model
        self.values = values
        self.actions = actions
        self.onClose = onClose
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Controls", bundle: #bundle).font(.headline)
                Spacer()
                Button { onClose() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless)
                    .help(Text("Close Controls", bundle: #bundle))
                    .accessibilityLabel(Text("Close Controls", bundle: #bundle))
                    .accessibilityIdentifier("simulator-controls-close")
            }
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.l)
            Form {
                ForEach(Array(model.sections.enumerated()), id: \.offset) { _, section in
                    sectionView(section)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-controls-panel")
    }

    @ViewBuilder private func sectionView(_ section: SimulatorControlsModel.Section) -> some View {
        switch section {
        case .display:
            Section {
                Picker(selection: choice(.appearance)) {
                    Text("Light", bundle: #bundle).tag(String?.some("light"))
                    Text("Dark", bundle: #bundle).tag(String?.some("dark"))
                } label: { Text("Appearance", bundle: #bundle) }
                    .accessibilityIdentifier("simulator-control-appearance")
                Picker(selection: choice(.contentSize)) {
                    ForEach(SimulatorControlsModel.contentSizes, id: \.self) { size in
                        Text(verbatim: SimulatorControlsText.contentSize(size)).tag(String?.some(size))
                    }
                } label: { Text("Text Size", bundle: #bundle) }
                    .accessibilityIdentifier("simulator-control-content-size")
                toggle(.increaseContrast, Text("Increase Contrast", bundle: #bundle), id: "simulator-control-increase-contrast")
            } header: { Text("Display", bundle: #bundle) }
        case .accessibility:
            Section {
                toggle(.reduceMotion, Text("Reduce Motion", bundle: #bundle), id: "simulator-control-reduce-motion")
                toggle(.reduceTransparency, Text("Reduce Transparency", bundle: #bundle),
                       id: "simulator-control-reduce-transparency")
                toggle(.buttonShapes, Text("Button Shapes", bundle: #bundle), id: "simulator-control-button-shapes")
                toggle(.voiceOver, Text("VoiceOver", bundle: #bundle), id: "simulator-control-voiceover")
                Picker(selection: choice(.colorFilter)) {
                    ForEach(SimulatorControlsModel.colorFilters, id: \.self) { filter in
                        Text(verbatim: SimulatorControlsText.colorFilter(filter)).tag(String?.some(filter))
                    }
                } label: { Text("Colour Filter", bundle: #bundle) }
                    .accessibilityIdentifier("simulator-control-color-filter")
            } header: { Text("Accessibility", bundle: #bundle) }
        case .accessibilityUnavailable(let reason):
            Section {
                Text(verbatim: reason).foregroundStyle(.secondary).accessibilityIdentifier("simulator-ax-unavailable")
                Button { actions.retryAccessibility() } label: { Text("Retry", bundle: #bundle) }
                    .accessibilityIdentifier("simulator-ax-retry")
            } header: { Text("Accessibility", bundle: #bundle) }
        case .environment:
            Section {
                TextField(text: $locationText, prompt: Text(verbatim: values.location ?? "37.3349, -122.0090")) {
                    Text("Latitude, longitude", bundle: #bundle)
                }
                .onSubmit(setLocation)
                .accessibilityIdentifier("simulator-location-field")
                HStack {
                    Button(action: setLocation) { Text("Set", bundle: #bundle) }
                        .disabled(SimulatorControlsModel.location(from: locationText) == nil)
                        .accessibilityIdentifier("simulator-location-set")
                    Button { actions.control(.locationClear, "") } label: { Text("Clear", bundle: #bundle) }
                        .accessibilityIdentifier("simulator-location-clear")
                }
            } header: { Text("Location", bundle: #bundle) }
        }
    }

    private func setLocation() {
        guard let location = SimulatorControlsModel.location(from: locationText) else { return }
        actions.control(.locationSet, location)
    }

    /// Shows the read-back value (nil: nothing selected); a change only sends.
    private func choice(_ setting: SimulatorSetting) -> Binding<String?> {
        Binding(get: { values[setting] }, set: { new in if let new { actions.control(setting, new) } })
    }

    private func toggle(_ setting: SimulatorSetting, _ title: Text, id: String) -> some View {
        Toggle(isOn: Binding(get: { SimulatorControlsModel.isOn(values[setting]) },
                             set: { actions.control(setting, SimulatorControlsModel.value($0)) })) { title }
            .accessibilityIdentifier(id)
    }
}
