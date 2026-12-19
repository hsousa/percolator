import PercolatorProtocol
import SwiftUI

/// Erase from the picker: the confirmation alert opens only once the popover has closed (an alert raised while the
/// popover dismisses can be dropped, and a dropped one would leave later clicks doing nothing).
struct SimulatorEraseRequest: Equatable {
    private(set) var pending = false

    /// Erase clicked. True = confirm now (no popover showing); else pending until the popover closes.
    mutating func request(popoverShown: Bool) -> Bool {
        guard popoverShown else { return true }
        pending = true
        return false
    }

    /// The popover's shown state changed. True = it closed with an Erase pending: confirm now (once).
    mutating func popoverChanged(shown: Bool) -> Bool {
        guard !shown, pending else { return false }
        pending = false
        return true
    }
}

/// The device popover: the session's own devices, booted (and booting) ones, the rest (a click boots a device that
/// isn't up), then Shut Down and Erase for the current device. Every choice closes the popover; Erase reports through `onErase` (the toolbar confirms once the
/// popover closed: `SimulatorEraseRequest`).
struct SimulatorDevicePicker: View {
    let sections: SimulatorPickerSections
    let current: String?
    let actions: SimulatorSurfaceActions
    let onErase: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss

    init(sections: SimulatorPickerSections, current: String?, actions: SimulatorSurfaceActions,
         onErase: @escaping @MainActor () -> Void) {
        self.sections = sections
        self.current = current
        self.actions = actions
        self.onErase = onErase
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            if let problem = sections.listProblem {
                Label { Text(verbatim: problem) } icon: { Image(systemName: "exclamationmark.triangle") }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Spacing.s).padding(.top, Spacing.s)
                    .accessibilityIdentifier("simulator-picker-problem")
            }
            if sections.isEmpty {
                if sections.listProblem == nil {
                    Text("No iOS simulators", bundle: #bundle)
                        .foregroundStyle(.secondary)
                        .padding(Spacing.m)
                        .accessibilityIdentifier("simulator-picker-empty")
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Spacing.xs) {
                        if !sections.session.isEmpty {
                            header(Text("This session", bundle: #bundle))
                                .accessibilityIdentifier("simulatorPicker.section.session")
                            ForEach(sections.session) { row($0) }
                        }
                        if !sections.booted.isEmpty {
                            header(Text("Booted", bundle: #bundle))
                            ForEach(sections.booted) { row($0) }
                        }
                        if !sections.available.isEmpty {
                            header(Text("Available", bundle: #bundle))
                            ForEach(sections.available) { row($0) }
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 360)
            }
            Divider().padding(.vertical, Spacing.xs)
            menuButton(Text("Shut Down", bundle: #bundle), id: "simulator-picker-shutdown", enabled: sections.canShutDown) {
                actions.shutDown()
            }
            menuButton(Text("Erase Content and Settings…", bundle: #bundle), id: "simulator-picker-erase",
                       enabled: sections.canErase) {
                onErase()
            }
        }
        .padding(Spacing.m)
        .frame(width: ContentWidth.simulatorPicker)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("simulator-picker")
    }

    private func header(_ title: Text) -> some View {
        title.font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.s).padding(.top, Spacing.s)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ device: SimulatorDevice) -> some View {
        let isCurrent = device.udid == current
        let presentation = SimulatorDeviceRow(device)
        return Button {
            dismiss()
            actions.pick(SimulatorPickerSections.pick(device))
        } label: {
            HStack(spacing: Spacing.m) {
                Image(systemName: "checkmark").font(.caption.weight(.semibold)).opacity(isCurrent ? 1 : 0)
                VStack(alignment: .leading, spacing: 0) {
                    // The device and its runtime keep their width; only the context gives way.
                    HStack(spacing: Spacing.s) {
                        Text(verbatim: presentation.title).lineLimit(1).layoutPriority(2)
                        Text(verbatim: "·").foregroundStyle(.secondary).accessibilityHidden(true)
                        Text(verbatim: presentation.runtime).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    }
                    if let context = presentation.context {
                        Text(verbatim: context).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                }
                Spacer(minLength: 0)
                if device.state == .booting {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, Spacing.s).padding(.vertical, Spacing.xs)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: Self.rowLabel(device)))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier("simulator-picker-device-\(device.udid)")
    }

    private func menuButton(_ title: Text, id: String, enabled: Bool, action: @escaping @MainActor () -> Void) -> some View {
        Button {
            // Action first: Erase records itself as pending while the popover still shows.
            action()
            dismiss()
        } label: {
            title.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, Spacing.s).padding(.vertical, Spacing.xs)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityIdentifier(id)
    }

    /// A booted (or booting) device reads as itself; one that isn't is "Boot <name>" (a click boots it).
    static func rowLabel(_ device: SimulatorDevice) -> String {
        let spoken = [device.name, device.runtime, SimulatorDeviceRow(device).spokenContext].compactMap(\.self).joined(separator: ", ")
        return switch SimulatorPickerSections.pick(device) {
        case .select: spoken
        case .bootAndSelect: String(localized: "Boot \(spoken)", bundle: #bundle)
        }
    }
}
