import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Presets, a custom colour and Reset for one project's tint. Every choice goes to the daemon (a custom colour once the
/// picker settles); the swatch changes when the daemon's `project.upserted` arrives.
struct TintPopover: View {
    @Environment(AppModel.self) private var app
    let project: Project
    let scene: SceneModel
    /// The custom colour the picker last chose and the daemon hasn't been sent yet; nil shows the project's tint.
    @State private var picked: String?
    /// The last custom colour sent, so closing the popover doesn't send it again.
    @State private var sent: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            let columns = Array(repeating: GridItem(.fixed(28), spacing: Spacing.m), count: 5)
            LazyVGrid(columns: columns, spacing: Spacing.m) {
                ForEach(ProjectTint.presets, id: \.hex) { preset in
                    Button { choose(preset.hex) } label: {
                        ZStack {
                            Circle().fill(ProjectTint.color(hex: preset.hex))
                            if project.tint == preset.hex {
                                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                            }
                        }
                        .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .help(Text(preset.name))
                    .accessibilityLabel(Text(preset.name))
                    .accessibilityIdentifier("tint-preset-\(preset.hex)")
                }
            }
            HStack {
                ColorPicker("Custom", selection: customColor, supportsOpacity: false)
                    .accessibilityIdentifier("tint-custom")
                    // A drag sends one change per step: only the colour it rests on for a moment goes to the daemon.
                    .task(id: picked) {
                        guard let picked, picked != project.tint else { return }
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        sent = picked
                        set(picked)
                    }
                    .onDisappear {
                        // Closed before the picker settled.
                        if let picked, picked != sent, picked != project.tint { set(picked) }
                    }
                Spacer()
                Button("Reset") { choose(nil) }
                    .disabled(project.tint == nil)
                    .accessibilityIdentifier("tint-reset")
            }
        }
        .padding(Spacing.l)
        .frame(width: 220)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tint-popover")
    }

    private var customColor: Binding<Color> {
        Binding(
            get: { ProjectTint.pickerColor(hex: picked ?? project.tint) },
            set: { picked = ProjectTint.hex(from: $0) }
        )
    }

    /// A preset or Reset: replaces any custom colour still waiting to be sent.
    private func choose(_ hex: String?) {
        picked = nil
        sent = nil
        set(hex)
    }

    private func set(_ hex: String?) {
        Task {
            do { try await app.store.setProjectTint(project.id, tint: hex) } catch {
                scene.errorMessage = UserMessage.text(for: error)
            }
        }
    }
}
