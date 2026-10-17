import SwiftUI

struct SlashCommandPopover: View {
    let commands: [String]
    let onPick: (String) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(commands.prefix(12), id: \.self) { command in
                    Button { onPick(command) } label: {
                        Text(verbatim: "/\(command)").font(.callout.monospaced())
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Spacing.xs).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("slash-command-\(command)")
                }
            }
            .padding(Spacing.m)
        }
        .frame(width: 280).frame(maxHeight: 240)
    }
}
