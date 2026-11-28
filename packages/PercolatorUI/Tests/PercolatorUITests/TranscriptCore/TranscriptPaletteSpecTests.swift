import Testing
@testable import PercolatorUI

/// #984: the colour each palette role is, shared by the AppKit and UIKit palettes: pinned so the two apps paint the same
/// roles (the SwiftUI rows' colours, #813 opacities multiplied).
@Suite(.timeLimit(.minutes(1))) struct TranscriptPaletteSpecTests {
    typealias Spec = TranscriptPalette.Spec

    static let expected: [(TranscriptPalette.Colour, Spec)] = [
        (.text(.primary), Spec(base: .label)), (.text(.code), Spec(base: .label)),
        (.text(.secondary), Spec(base: .secondaryLabel)), (.text(.link), Spec(base: .accent)),
        (.text(.error), Spec(base: .red)),
        (.text(.keyword), Spec(base: .syntax(SyntaxPalette.keyword))), (.text(.string), Spec(base: .syntax(SyntaxPalette.string))),
        (.text(.comment), Spec(base: .syntax(SyntaxPalette.comment))), (.text(.number), Spec(base: .syntax(SyntaxPalette.number))),
        (.text(.function), Spec(base: .syntax(SyntaxPalette.function))), (.text(.type), Spec(base: .syntax(SyntaxPalette.type))),
        (.text(.property), Spec(base: .syntax(SyntaxPalette.property))),
        (.text(.added), Spec(base: .diffAdded)), (.text(.removed), Spec(base: .diffRemoved)),
        (.tint(.primary), Spec(base: .label)), (.tint(.secondary), Spec(base: .secondaryLabel)),
        (.tint(.tertiary), Spec(base: .tertiaryLabel)), (.tint(.error), Spec(base: .red)),
        (.tint(.waiting), Spec(base: .orange)), (.tint(.success), Spec(base: .green)), (.tint(.accent), Spec(base: .accent)),
        (.fill(.quaternary), Spec(base: .quaternaryLabel)), (.fill(.quaternaryHalf), Spec(base: .quaternaryLabel, opacity: 0.5)),
        (.fill(.diffAdded), Spec(base: .diffAdded, opacity: DiffLayout.washOpacity)),
        (.fill(.diffRemoved), Spec(base: .diffRemoved, opacity: DiffLayout.washOpacity)),
        (.fill(.code), Spec(base: .syntax(SyntaxPalette.fill))),
        (.text(.waiting), Spec(base: .waitingText)),
        (.fill(.waitingWash), Spec(base: .orange, opacity: TurnActivityMetrics.waitingWashOpacity)),
        (.rule, Spec(base: .separator)), (.bubble, Spec(base: .secondarySystemFill)),
        (.chip, Spec(base: .label, opacity: ChipRects.opacity)),
        (.token, Spec(base: .label, opacity: PromptTokenRuns.chipBackgroundOpacity)),
        (.quoteBar, Spec(base: .secondaryLabel, opacity: 0.5)),
        (.thoughtBar, Spec(base: .quaternaryLabel)), (.imagePlaceholder, Spec(base: .quaternaryLabel)),
        (.selection(emphasized: true), Spec(base: .selection(emphasized: true))),
        (.selection(emphasized: false), Spec(base: .selection(emphasized: false))),
    ]

    @Test func everyColourHasItsRole() {
        for (colour, spec) in Self.expected {
            #expect(TranscriptPalette.spec(colour) == spec, "\(colour)")
        }
    }
}
