import SwiftUI

struct SlashCommandPopover: View {
    let commands: [SlashCommandEntry]
    let onPick: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(commands.prefix(12)) { command in
                    Button { onPick(command.name) } label: {
                        HStack {
                            Text(verbatim: "/\(command.name)").font(.callout.monospaced())
                            Spacer(minLength: Spacing.m)
                            if command.isNative {
                                Text("Built in", bundle: .module).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Spacing.xs).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("slash-command-\(command.name)")
                    .accessibilityValue(command.isNative ? "builtIn" : "claude")
                }
            }
            .padding(Spacing.m)
        }
        .frame(width: 280).frame(maxHeight: 240)
    }
}
