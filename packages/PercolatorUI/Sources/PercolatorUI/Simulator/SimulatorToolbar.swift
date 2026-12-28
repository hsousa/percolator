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
    /// Its own: what gives way in a narrow one.
    let width: Double
    /// Notes mode's button (#1648); nil: no notes here.
    let notes: SimulatorSurfaceNotes?
    /// The pin button was pressed in the popover: the popover's coming close means "pinned", not "dismissed".
    @State private var pinRequested = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(label: SimulatorDeviceLabel, state: SimulatorToolbarState, layout: SimulatorToolbarLayout, sections: SimulatorPickerSections,
         current: String?, controls: Binding<SimulatorControlsState>, controlsModel: SimulatorControlsModel,
         values: SimulatorSettingValues, showsFrame: Bool = true, actions: SimulatorSurfaceActions,
         onConfirmErase: @escaping @MainActor () -> Void, onShowPicker: @escaping @MainActor () -> Void = {}, zoom: SimulatorZoomActions = .none, inlineZoom: Bool = false, width: Double = .infinity,
         notes: SimulatorSurfaceNotes? = nil) {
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
        self.width = width
        self.notes = notes
    }

    private var compact: Bool { layout == .compact }
    private var hasSound: Bool { state.sound != nil }
    private var showsNotes: Bool {
        guard let notes, let item = notes.item else { return false }
        return SimulatorToolbarLayout.showsNotes(width: width, besideSound: hasSound, inUse: item.count > 0 || notes.model.isActive)
    }

    var body: some View {
        GlassEffectContainer(spacing: Spacing.m) {
            HStack(spacing: compact ? Spacing.s : Spacing.m) {
                deviceButton
                Spacer(minLength: compact ? Spacing.s : Spacing.m)
                if SimulatorToolbarLayout.showsZoom(width: width, besideSound: hasSound, besideNotes: showsNotes) {
                    SimulatorZoomGroup(zoom: zoom, inline: inlineZoom)
                        .padding(.horizontal, Spacing.s)
                        .padding(.vertical, Spacing.xs)
                        .glassEffect(in: .capsule)
                        .fixedSize()
                }
                HStack(spacing: Spacing.xs) {
                    if let sound = state.sound.map(SimulatorSoundButton.init) {
                        SimulatorIconButton(systemImage: sound.systemImage, title: Text(verbatim: sound.title), id: SimulatorSoundButton.id,
                                            enabled: true, help: Text(verbatim: sound.help)) {
                            actions.setSound(sound.turnsOn)
                        }
                    }
                    if showsNotes, let notes { SimulatorNotesButton(notes: notes) }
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
                    .popover(isPresented: popoverPresented, opening: .bottom) { controlsPopover }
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
        SimulatorDeviceButton(label: label, sections: sections, current: current, actions: actions, style: compact ? .compact : .wide,
                              onConfirmErase: onConfirmErase, onShowPicker: onShowPicker)
    }

}

/// The device button (opens the picker popover below it; Erase confirms only once the popover has closed). `style`:
/// `.compact` glyph + truncated name, `.wide` adds the runtime line, `.chip` = a 44 pt high part of the iOS nav bar's
/// first glass group (#1264), naming the device only when `named`.
struct SimulatorDeviceButton: View {
    enum Style: Equatable { case compact, wide, chip(named: Bool) }

    let label: SimulatorDeviceLabel
    let sections: SimulatorPickerSections
    let current: String?
    let actions: SimulatorSurfaceActions
    let style: Style
    let onConfirmErase: @MainActor () -> Void
    let onShowPicker: @MainActor () -> Void
    @State private var showsPicker = false
    @State private var erase = SimulatorEraseRequest()

    private var showsName: Bool { style != .chip(named: false) }

    var body: some View {
        Button { showsPicker.toggle() } label: {
            HStack(spacing: Spacing.s) {
                // Secondary beside the name; alone (an unnamed chip) it is the control and reads as one, not disabled.
                Image(systemName: "iphone").foregroundStyle(showsName ? .secondary : .primary)
                if showsName {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: label.title).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                        if style == .wide, let subtitle = label.subtitle {
                            Text(verbatim: subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .layoutPriority(-1)
                }
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, style == .wide ? Spacing.l : Spacing.m)
            .padding(.vertical, isChip ? 0 : Spacing.s)
            .frame(minHeight: isChip ? PaneBarMetrics.control : nil)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .modifier(OwnGlass(enabled: !isChip))
        .help(style == .wide ? Text("Choose Simulator", bundle: #bundle) : Text(verbatim: SimulatorToolbar.fullName(label)))
        .accessibilityLabel(Text(verbatim: SimulatorToolbar.deviceAccessibilityLabel(label)))
        .accessibilityIdentifier("simulator-device-button")
        .popover(isPresented: $showsPicker, opening: .bottom) {
            SimulatorDevicePicker(sections: sections, current: current, actions: actions) {
                if erase.request(popoverShown: showsPicker) { onConfirmErase() }
            }
        }
        .onChange(of: showsPicker) { _, shown in
            if shown { onShowPicker() }
            if erase.popoverChanged(shown: shown) { onConfirmErase() }
        }
    }

    private var isChip: Bool { if case .chip = style { true } else { false } }

    /// The Mac bar's button is its own capsule; the chip sits in its group's glass.
    private struct OwnGlass: ViewModifier {
        let enabled: Bool

        func body(content: Content) -> some View {
            if enabled { content.glassEffect(in: .capsule) } else { content }
        }
    }
}

extension SimulatorToolbar {
    /// "Device: <title>, <subtitle>" (subtitle only when there is one).
    static func deviceAccessibilityLabel(_ label: SimulatorDeviceLabel) -> String {
        String(localized: "Device: \(fullName(label))", bundle: #bundle)
    }

    /// "<title>, <subtitle>": the compact device button's tooltip (its text is truncated, the runtime hidden).
    static func fullName(_ label: SimulatorDeviceLabel) -> String {
        [label.fullTitle ?? label.title, label.subtitle].compactMap(\.self).joined(separator: ", ")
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
