import SwiftUI

/// The badge for a session row: spinner while running, a symbol otherwise. Orange (waiting) pulses unless Reduce
/// Motion is on.
public struct StatusBadge: View {
    private let presentation: StatusPresentation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(_ presentation: StatusPresentation) {
        self.presentation = presentation
    }

    public var body: some View {
        Group {
            if let symbol = presentation.symbol {
                Image(systemName: symbol)
                    .imageScale(symbol == "circle.fill" ? .small : .medium)
                    .symbolEffect(.pulse, isActive: presentation.tone == .waiting && !reduceMotion)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .foregroundStyle(style)
        .accessibilityLabel(Text(presentation.label))
    }

    private var style: AnyShapeStyle {
        switch presentation.tone {
        case .tint: AnyShapeStyle(.tint)
        case .waiting: AnyShapeStyle(Color.statusWaiting)
        case .error: AnyShapeStyle(Color.statusError)
        case .secondary: AnyShapeStyle(.secondary)
        }
    }
}
