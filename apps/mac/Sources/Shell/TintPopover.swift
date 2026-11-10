import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// The sidebar's tint popover: the `TintPicker` (`tint-popover`).
struct TintPopover: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope

    var body: some View {
        TintPicker(project: project, scene: scene, host: host)
            .padding(Spacing.l)
            .frame(width: 220)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("tint-popover")
    }
}

/// The default colour, the presets and a custom colour for one project's tint (the tint popover and the Settings tab).
/// The swatch of the colour in effect is checked (Default while the project has no tint) and the custom well shows it.
/// Every choice goes to the daemon (a custom colour once the picker settles); the check moves when the daemon's
/// `project.upserted` arrives. The caller sets the container's accessibility identifier.
struct TintPicker: View {
    let project: Project
    let scene: SceneModel
    let host: HostScope
    /// Where the swatches and the custom well line up: leading in the popover, trailing as a Settings row's value.
    var alignment: HorizontalAlignment = .leading
    /// The custom colour the picker last chose and the daemon hasn't been sent yet; nil shows the project's tint.
    @State private var picked: String?
    /// The last custom colour sent, so closing the popover doesn't send it again.
    @State private var sent: String?

    /// Swatches per row: Default and the ten presets in two rows.
    private static let columns = 6

    /// The tint in effect as the picker shows it; nil = Default (`ProjectTint.shown`).
    private var current: String? { ProjectTint.shown(project.settings) }

    var body: some View {
        VStack(alignment: alignment, spacing: Spacing.l) {
            Grid(horizontalSpacing: Spacing.m, verticalSpacing: Spacing.m) {
                ForEach(Array(swatchRows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        ForEach(row, id: \.self) { hex in swatch(hex) }
                    }
                }
            }
            ColorPicker("Custom", selection: customColor, supportsOpacity: false)
                .accessibilityIdentifier("tint-custom")
                // A drag sends one change per step: only the colour it rests on for a moment goes to the daemon.
                .task(id: picked) {
                    guard let picked, picked != current else { return }
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled else { return }
                    sent = picked
                    set(picked)
                }
                .onDisappear {
                    // Closed (or the tab left) before the picker settled.
                    if let picked, picked != sent, picked != current { set(picked) }
                }
        }
    }

    /// The swatches' tints (nil = Default, first), cut into rows.
    private var swatchRows: [[String?]] {
        let all: [String?] = [nil] + ProjectTint.presets.map(\.hex)
        return stride(from: 0, to: all.count, by: Self.columns).map { Array(all[$0..<min($0 + Self.columns, all.count)]) }
    }

    /// One swatch: a preset, or Default (nil: the system accent colour, `tint-reset`, which clears the tint).
    private func swatch(_ hex: String?) -> some View {
        let isCurrent = hex.map { current == $0 } ?? ProjectTint.isDefault(current)
        let name = hex.flatMap { hex in ProjectTint.presets.first { $0.hex == hex }?.name } ?? "Default"
        return Button { choose(hex) } label: {
            ZStack {
                Circle().fill(ProjectTint.color(hex: hex))
                if isCurrent {
                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                }
            }
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .help(Text(name))
        .accessibilityLabel(Text(name))
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .accessibilityIdentifier(hex.map { "tint-preset-\($0)" } ?? "tint-reset")
    }

    private var customColor: Binding<Color> {
        Binding(
            get: { ProjectTint.pickerColor(hex: picked ?? current) },
            set: { picked = ProjectTint.hex(from: $0) }
        )
    }

    /// A preset or Reset: replaces any custom colour still waiting to be sent.
    private func choose(_ hex: String?) {
        picked = nil
        sent = nil
        set(hex)
    }

    /// Writes the User scope (`SettingWrite.pick`): Default, or the colour Shared already holds, removes the User value.
    private func set(_ hex: String?) {
        let write = SettingWrite.pick(hex.map { .string($0) }, key: .tint, in: project.settings)
        Task {
            do { try await host.store.updateProjectSetting(project.id, write) } catch {
                scene.errorMessage = ErrorMessage.text(for: error)
            }
        }
    }
}
