import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Presets, a custom colour and Reset for one project's tint. Every choice goes to the daemon; the swatch changes
/// when the daemon's `project.upserted` arrives.
struct TintPopover: View {
    @Environment(AppModel.self) private var app
    let project: Project
    let scene: SceneModel
    @State private var custom = Color.accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            let columns = Array(repeating: GridItem(.fixed(28), spacing: Spacing.m), count: 5)
            LazyVGrid(columns: columns, spacing: Spacing.m) {
                ForEach(ProjectTint.presets, id: \.hex) { preset in
                    Button { set(preset.hex) } label: {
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
                ColorPicker("Custom", selection: $custom, supportsOpacity: false)
                    .onChange(of: custom) { _, color in
                        if let hex = ProjectTint.hex(from: color) { set(hex) }
                    }
                Spacer()
                Button("Reset") { set(nil) }
                    .disabled(project.tint == nil)
                    .accessibilityIdentifier("tint-reset")
            }
        }
        .padding(Spacing.l)
        .frame(width: 220)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tint-popover")
    }

    private func set(_ hex: String?) {
        Task {
            do { try await app.store.setProjectTint(project.id, tint: hex) } catch {
                scene.errorMessage = UserMessage.text(for: error)
            }
        }
    }
}
