#if os(macOS)
import AppKit
#endif
import PercolatorProtocol
import SwiftUI

/// The simulator tab's top glass bar (app-level): the device button (opens the picker) on the left, Screenshot and
/// Controls (`SimulatorIconButton`s, each disabled unless its `SimulatorToolbarState` flag is on) on the right. Device
/// buttons (Home/Lock/Rotate, poses) live in `SimulatorBottomBar`. `layout` (`SimulatorToolbarLayout`, from the surface's
/// width): compact shows the device glyph + a truncated name, wide adds the runtime line.
struct SimulatorToolbar: View {
    let label: SimulatorDeviceLabel
    let state: SimulatorToolbarState
    let layout: SimulatorToolbarLayout
    let sections: SimulatorPickerSections
    let current: String?
    @Binding var controls: SimulatorControlsState
    let controlsModel: SimulatorControlsModel
    let values: SimulatorSettingValues
    let showsFrame: Bool
    let actions: SimulatorSurfaceActions
    /// Raises the surface's Erase confirmation, only once the picker popover has closed.
    let onConfirmErase: @MainActor () -> Void
    /// The picker is opening.
    let onShowPicker: @MainActor () -> Void
    /// Zoom (#292): its own capsule, four buttons when `inlineZoom` else one menu.
    let zoom: SimulatorZoomActions
    let inlineZoom: Bool
    @State private var showsPicker = false
    /// The pin button was pressed in the popover: the popover's coming close means "pinned", not "dismissed".
    @State private var pinRequested = false
    @State private var erase = SimulatorEraseRequest()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(label: SimulatorDeviceLabel, state: SimulatorToolbarState, layout: SimulatorToolbarLayout, sections: SimulatorPickerSections,
         current: String?, controls: Binding<SimulatorControlsState>, controlsModel: SimulatorControlsModel,
         values: SimulatorSettingValues, showsFrame: Bool = true, actions: SimulatorSurfaceActions,
         onConfirmErase: @escaping @MainActor () -> Void, onShowPicker: @escaping @MainActor () -> Void = {}, zoom: SimulatorZoomActions = .none, inlineZoom: Bool = false) {
        self.label = label
        self.state = state
        self.layout = layout
        self.sections = sections
        self.current = current
        _controls = controls
        self.controlsModel = controlsModel
        self.values = values
        self.showsFrame = showsFrame
        self.actions = actions
        self.onConfirmErase = onConfirmErase
        self.onShowPicker = onShowPicker
        self.zoom = zoom
        self.inlineZoom = inlineZoom
    }

    private var compact: Bool { layout == .compact }

    var body: some View {
        GlassEffectContainer(spacing: Spacing.m) {
            HStack(spacing: compact ? Spacing.s : Spacing.m) {
                deviceButton
                Spacer(minLength: compact ? Spacing.s : Spacing.m)
                SimulatorZoomGroup(zoom: zoom, inline: inlineZoom)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, Spacing.xs)
                    .glassEffect(in: .capsule)
                    .fixedSize()
                HStack(spacing: Spacing.xs) {
                    SimulatorIconButton(systemImage: "camera", title: Text("Screenshot", bundle: #bundle), id: "simulator-screenshot",
                                        enabled: state.screenshot,
                                        help: Text("Screenshot (Option-click to save to a file)", bundle: #bundle)) {
                        actions.screenshot(Self.optionDown())
                    }
                    SimulatorIconButton(systemImage: "slider.horizontal.3", title: Text("Controls", bundle: #bundle),
                                        id: "simulator-controls", enabled: state.controls) {
                        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controls = controls.toggledByButton }
                    }
                    .accessibilityValue(Text(verbatim: controls.accessibilityValue))
                    .popover(isPresented: popoverPresented, arrowEdge: .bottom) { controlsPopover }
                    // The intent is one-shot: whatever leaves `.pinned` (unpin, button, device gone) drops a setter-less one.
                    .onChange(of: controls) { _, new in if new != .pinned { pinRequested = false } }
                }
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, Spacing.xs)
                .glassEffect(in: .capsule)
                .fixedSize()
            }
        }
    }

    /// SwiftUI only ever sets this false (outside click, Esc, or the popover -> pinned switch, which must not hide).
    /// The popover closes itself when the pin button is pressed, and that close can reach this setter before the pin's
    /// state write is visible (VM-traced: `pin from popover`, then `set false from popover`), so `pinRequested` carries
    /// the intent instead of trusting the order.
    private var popoverPresented: Binding<Bool> {
        Binding(get: { controls == .popover }, set: { shown in
            guard !shown else { return }
            controls = controls.dismissedByPopover(pinRequested: pinRequested)
            pinRequested = false
        })
    }

    private var controlsPopover: some View {
        ZStack {
            SimulatorControlsPanel.placementAnchor
            SimulatorControlsPanel(
                model: controlsModel, values: values, showsFrame: showsFrame, actions: actions, pinned: false,
                onPin: {
                    pinRequested = controls == .popover
                    withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controls = controls.pinToggled }
                },
                onClose: {})  // no close button in a popover (an outside click closes it)
        }
        .frame(width: SimulatorControlsState.popoverWidth, height: SimulatorControlsState.popoverHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-controls-popover")
    }

    private var deviceButton: some View {
        Button { showsPicker.toggle() } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: "iphone").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: label.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                    if !compact, let subtitle = label.subtitle {
                        Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .layoutPriority(-1)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, compact ? Spacing.m : Spacing.l)
            .padding(.vertical, Spacing.s)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .glassEffect(in: .capsule)
        .help(compact ? Text(verbatim: Self.fullName(label)) : Text("Choose Simulator", bundle: #bundle))
        .accessibilityLabel(Text(verbatim: Self.deviceAccessibilityLabel(label)))
        .accessibilityIdentifier("simulator-device-button")
        .popover(isPresented: $showsPicker, arrowEdge: .bottom) {
            SimulatorDevicePicker(sections: sections, current: current, actions: actions) {
                if erase.request(popoverShown: showsPicker) { onConfirmErase() }
            }
        }
        .onChange(of: showsPicker) { _, shown in
            if shown { onShowPicker() }
            if erase.popoverChanged(shown: shown) { onConfirmErase() }
        }
    }

    /// "Device: <title>, <subtitle>" (subtitle only when there is one).
    static func deviceAccessibilityLabel(_ label: SimulatorDeviceLabel) -> String {
        String(localized: "Device: \(fullName(label))", bundle: #bundle)
    }

    /// "<title>, <subtitle>": the compact device button's tooltip (its text is truncated, the runtime hidden).
    static func fullName(_ label: SimulatorDeviceLabel) -> String {
        [label.title, label.subtitle].compactMap(\.self).joined(separator: ", ")
    }

    /// Option held at click time: Screenshot saves straight to a file.
    @MainActor static func optionDown() -> Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }
}
