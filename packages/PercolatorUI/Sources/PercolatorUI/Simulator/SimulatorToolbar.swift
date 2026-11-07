#if os(macOS)
import AppKit
#endif
import PercolatorProtocol
import SwiftUI

/// The simulator tab's floating glass bar: the device button (opens the picker) on the left, icon-only device buttons on
/// the right. Every icon-only button carries `.help` and an accessibility label; each is disabled unless its
/// `SimulatorToolbarState` flag is on. `layout` (`SimulatorToolbarLayout`, from the surface's width) picks wide or
/// compact: compact shows the device glyph + a truncated name and folds Home/Lock/Rotate (and Pose on a foldable, as a
/// submenu of the three poses) into `simulator-overflow`. Wide: Pose (`SimulatorPoseButton`) sits between Rotate and
/// Screenshot, only on a foldable.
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
                    if compact {
                        overflowMenu
                    } else {
                        icon("house", Text("Home", bundle: #bundle), id: "simulator-home", enabled: state.home) { actions.press(.home) }
                        icon("lock", Text("Lock", bundle: #bundle), id: "simulator-lock", enabled: state.lock) { actions.press(.lock) }
                        icon("rotate.right", Text("Rotate", bundle: #bundle), id: "simulator-rotate", enabled: state.rotate) {
                            actions.rotate()
                        }
                        if state.foldable { SimulatorPoseButton(state: state, fold: actions.fold) }
                    }
                    icon("camera", Text("Screenshot", bundle: #bundle), id: "simulator-screenshot", enabled: state.screenshot,
                         help: Text("Screenshot (Option-click to save to a file)", bundle: #bundle)) {
                        actions.screenshot(Self.optionDown())
                    }
                    icon("slider.horizontal.3", Text("Controls", bundle: #bundle), id: "simulator-controls", enabled: state.controls) {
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

    /// Compact: Home, Lock and Rotate as menu items (same ids, titles, disabled states), then the Pose submenu on a foldable.
    private var overflowMenu: some View {
        Menu {
            Button { actions.press(.home) } label: { Label { Text("Home", bundle: #bundle) } icon: { Image(systemName: "house") } }
                .disabled(!state.home)
                .accessibilityIdentifier("simulator-home")
            Button { actions.press(.lock) } label: { Label { Text("Lock", bundle: #bundle) } icon: { Image(systemName: "lock") } }
                .disabled(!state.lock)
                .accessibilityIdentifier("simulator-lock")
            Button { actions.rotate() } label: {
                Label { Text("Rotate", bundle: #bundle) } icon: { Image(systemName: "rotate.right") }
            }
            .disabled(!state.rotate)
            .accessibilityIdentifier("simulator-rotate")
            if state.foldable { SimulatorPoseMenu(state: state, fold: actions.fold) }
        } label: {
            Image(systemName: "ellipsis").font(.body).frame(width: 28, height: 28).contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(Text("More", bundle: #bundle))
        .accessibilityLabel(Text("More", bundle: #bundle))
        .accessibilityIdentifier("simulator-overflow")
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

    private func icon(
        _ systemImage: String, _ title: Text, id: String, enabled: Bool, help: Text? = nil, action: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage).font(.body).frame(width: 28, height: 28).contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .disabled(!enabled)
        .help(help ?? title)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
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
