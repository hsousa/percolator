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

/// Where the controls panel is: hidden, a transient popover from the Controls button, or pinned (the persistent docked
/// panel / sheet). Pure transitions; the Controls button and the panel's pin/close buttons are the only drivers.
enum SimulatorControlsState: Equatable {
    case hidden, popover, pinned

    static let popoverWidth: CGFloat = 320
    static let popoverHeight: CGFloat = 420

    /// The Controls button: opens the popover, closes whatever is open (a pinned panel too).
    var toggledByButton: Self { self == .hidden ? .popover : .hidden }

    /// The pin button: popover <-> pinned (hidden stays: no panel to pin).
    var pinToggled: Self {
        switch self {
        case .popover: .pinned
        case .pinned: .popover
        case .hidden: .hidden
        }
    }

    /// SwiftUI set the popover binding false (outside click, Esc, or because we left `.popover` for `.pinned`): only a
    /// popover closes; a pinned panel must survive the binding's callback.
    var dismissedByPopover: Self { dismissedByPopover(pinRequested: false) }

    /// Same, but `pinRequested` (the pin button was pressed in the popover) makes the close a pin, however late the
    /// pin's own state write is seen: a popover closed that way ends pinned, never hidden.
    func dismissedByPopover(pinRequested: Bool) -> Self {
        if pinRequested, self == .popover || self == .pinned { return .pinned }
        return self == .popover ? .hidden : self
    }

    /// The Controls button turning disabled closes every state; re-enabling never reopens.
    func whenEnabled(_ enabled: Bool) -> Self { SimulatorSurfaceModel.closesControls(enabled: enabled) ? .hidden : self }

    /// The Controls button's accessibility value.
    var accessibilityValue: String {
        switch self {
        case .hidden: "hidden"
        case .popover: "shown"
        case .pinned: "pinned"
        }
    }
}

/// The panel header's buttons: the pin button always, the close X only while pinned (a popover closes on an outside click).
struct SimulatorControlsHeader: Equatable {
    var pinned: Bool

    var showsClose: Bool { pinned }
    var pinSymbol: String { pinned ? "pin.fill" : "pin" }
    var pinLabel: String {
        pinned ? String(localized: "Unpin Controls", bundle: #bundle) : String(localized: "Pin Controls", bundle: #bundle)
    }
    var pinValue: String { pinned ? "pinned" : "unpinned" }
}

/// The controls panel (a popover from the Controls button, or pinned: docked or a sheet; the surface places it). Every control shows the daemon's read-back value
/// (`values`; nil = no selection) and only sends `actions.control`: it never keeps a value the daemon didn't echo (the
/// next pushed state moves it). The location field's text is the person's typing, not a setting.
struct SimulatorControlsPanel: View {
    let model: SimulatorControlsModel
    let values: SimulatorSettingValues
    /// The client-local device frame toggle's value (#351).
    let showsFrame: Bool
    /// The frame toggle is offered (iOS draws the device frameless, #1264).
    let offersFrame: Bool
    let actions: SimulatorSurfaceActions
    let pinned: Bool
    let onPin: @MainActor () -> Void
    let onClose: @MainActor () -> Void
    @State private var locationText = ""

    init(model: SimulatorControlsModel, values: SimulatorSettingValues, showsFrame: Bool = true, offersFrame: Bool = true,
         actions: SimulatorSurfaceActions, pinned: Bool,
         onPin: @escaping @MainActor () -> Void, onClose: @escaping @MainActor () -> Void) {
        self.model = model
        self.values = values
        self.showsFrame = showsFrame
        self.offersFrame = offersFrame
        self.actions = actions
        self.pinned = pinned
        self.onPin = onPin
        self.onClose = onClose
    }

    /// A zero-size second child of a placement group: with the panel as the only child SwiftUI applies the group's
    /// `.accessibilityElement(children: .contain)` + id to the panel's own element instead of making a new one.
    static var placementAnchor: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Controls", bundle: #bundle).font(.headline)
                Spacer()
                let header = SimulatorControlsHeader(pinned: pinned)
                Button { onPin() } label: { Image(systemName: header.pinSymbol) }
                    .buttonStyle(.borderless)
                    .help(Text(verbatim: header.pinLabel))
                    .accessibilityLabel(Text(verbatim: header.pinLabel))
                    .accessibilityValue(Text(verbatim: header.pinValue))
                    .accessibilityIdentifier("simulator-controls-pin")
                if header.showsClose {
                    Button { onClose() } label: { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .help(Text("Close Controls", bundle: #bundle))
                        .accessibilityLabel(Text("Close Controls", bundle: #bundle))
                        .accessibilityIdentifier("simulator-controls-close")
                }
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
                ForEach(SimulatorControlsModel.displayRows(offersFrame: offersFrame), id: \.self) { row in displayRow(row) }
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

    @ViewBuilder private func displayRow(_ row: SimulatorControlsModel.DisplayRow) -> some View {
        switch row {
        case .appearance:
            Picker(selection: choice(.appearance)) {
                Text("Light", bundle: #bundle).tag(String?.some("light"))
                Text("Dark", bundle: #bundle).tag(String?.some("dark"))
            } label: { Text("Appearance", bundle: #bundle) }
                .accessibilityIdentifier(row.identifier)
        case .textSize:
            Picker(selection: choice(.contentSize)) {
                ForEach(SimulatorControlsModel.contentSizes, id: \.self) { size in
                    Text(verbatim: SimulatorControlsText.contentSize(size)).tag(String?.some(size))
                }
            } label: { Text("Text Size", bundle: #bundle) }
                .accessibilityIdentifier(row.identifier)
        case .increaseContrast:
            toggle(.increaseContrast, Text("Increase Contrast", bundle: #bundle), id: row.identifier)
        case .deviceFrame:
            // Client-local: shows the host's value and only asks it to change (no local copy).
            Toggle(isOn: Binding(get: { showsFrame }, set: { actions.setShowsFrame($0) })) {
                Text("Show device frame", bundle: #bundle)
            }
            .accessibilityIdentifier(row.identifier)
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
