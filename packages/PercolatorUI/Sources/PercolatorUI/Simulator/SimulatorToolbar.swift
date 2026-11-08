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
    @Binding var controlsShown: Bool
    let actions: SimulatorSurfaceActions
    /// Raises the surface's Erase confirmation, only once the picker popover has closed.
    let onConfirmErase: @MainActor () -> Void
    @State private var showsPicker = false
    @State private var erase = SimulatorEraseRequest()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(label: SimulatorDeviceLabel, state: SimulatorToolbarState, layout: SimulatorToolbarLayout, sections: SimulatorPickerSections,
         current: String?, controlsShown: Binding<Bool>, actions: SimulatorSurfaceActions,
         onConfirmErase: @escaping @MainActor () -> Void) {
        self.label = label
        self.state = state
        self.layout = layout
        self.sections = sections
        self.current = current
        _controlsShown = controlsShown
        self.actions = actions
        self.onConfirmErase = onConfirmErase
    }

    private var compact: Bool { layout == .compact }

    var body: some View {
        GlassEffectContainer(spacing: Spacing.m) {
            HStack(spacing: compact ? Spacing.s : Spacing.m) {
                deviceButton
                Spacer(minLength: compact ? Spacing.s : Spacing.m)
                HStack(spacing: Spacing.xs) {
                    SimulatorIconButton(systemImage: "camera", title: Text("Screenshot", bundle: #bundle), id: "simulator-screenshot",
                                        enabled: state.screenshot,
                                        help: Text("Screenshot (Option-click to save to a file)", bundle: #bundle)) {
                        actions.screenshot(Self.optionDown())
                    }
                    SimulatorIconButton(systemImage: "slider.horizontal.3", title: Text("Controls", bundle: #bundle),
                                        id: "simulator-controls", enabled: state.controls) {
                        withAnimation(Motion.toggle(reduceMotion: reduceMotion)) { controlsShown.toggle() }
                    }
                    .accessibilityValue(controlsShown ? Text(verbatim: "shown") : Text(verbatim: "hidden"))
                }
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, Spacing.xs)
                .glassEffect(in: .capsule)
                .fixedSize()
            }
        }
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
