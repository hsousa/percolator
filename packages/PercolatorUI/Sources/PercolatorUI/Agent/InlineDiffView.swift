import SwiftUI

/// A unified diff: low-opacity add/remove backgrounds plus a `+`/`−` gutter (never colour alone).
public struct InlineDiffView: View {
    let lines: [DiffLine]
    let language: String?
    @State private var highlighted: HighlightedText.Tagged<[DiffLine]>?

    public init(lines: [DiffLine], language: String? = nil) {
        self.lines = lines
        self.language = language
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text(verbatim: Self.gutter(line.kind)).foregroundStyle(.secondary).frame(width: 12)
                    if let styled = styledLines[safe: index] { Text(styled) } else { Text(verbatim: line.text.isEmpty ? " " : line.text) }
                    Spacer(minLength: 0)
                }
                .font(.callout.monospaced())
                .padding(.horizontal, Spacing.m)
                .background(Self.background(line.kind))
            }
        }
        .textSelection(.enabled)
        .clipShape(.rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary))
        .accessibilityElement(children: .contain)
        .task(id: lines) {
            guard let language, lines.count <= Self.maxHighlightedLines else { highlighted = nil; return }
            let lines = lines
            let result = await HighlightedText.cancellable {
                lines.map { HighlightedText.attributed($0.text, spans: HighlightedText.highlighter.spans(for: $0.text, language: language)) }
            }
            guard !Task.isCancelled, let result else { return }
            highlighted = .init(source: lines, text: result)
        }
    }

    static let maxHighlightedLines = 2_000

    /// Highlighted lines when they belong to the current `lines`, else none (plain).
    private var styledLines: [AttributedString] {
        HighlightedText.pick(highlighted, for: lines, plain: [])
    }

    nonisolated static func gutter(_ kind: DiffLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "−"
        case .context: " "
        }
    }

    private static func background(_ kind: DiffLine.Kind) -> Color {
        switch kind {
        case .added: .diffAdded.opacity(0.18)
        case .removed: .diffRemoved.opacity(0.18)
        case .context: .clear
        }
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}
