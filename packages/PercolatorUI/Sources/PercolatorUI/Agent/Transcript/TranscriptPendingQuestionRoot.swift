import SwiftUI

/// The hosted pending request row's root (#939, both hosts: the Mac's `TranscriptPendingQuestionCell`, the iOS
/// `TranscriptPendingQuestionView`): the card at its own height (top-aligned, never stretched to the row), reporting
/// that height. The Mac's cell passes the pointer over it (`QuestionPointer`, #770), located in the root's space.
struct TranscriptPendingQuestionRoot: View {
    let pending: PendingQuestion
    let host: PendingQuestionHost
    var pointer: QuestionPointer?
    let report: (Double) -> Void

    var body: some View {
        QuestionPointerSpace {
            PendingQuestionRow(pending: pending, host: host)
                .fixedSize(horizontal: false, vertical: true)
                .onGeometryChange(for: Double.self) { $0.size.height } action: { report($0) }
        }
        .environment(\.questionPointer, pointer)
        .transcriptStyleEnvironment()
    }
}

/// `QuestionPointer.space` = the hosting view's bounds, the content at their top even while taller than them (a row
/// not yet grown to the card): a bare `.frame(alignment: .top)` centred an overflowing card and its space with it, so
/// the pointer (located from the hosting view's top-left) hit the row half the overflow away.
struct QuestionPointerSpace<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Color.clear
            .overlay(alignment: .top) { content }
            .coordinateSpace(.named(QuestionPointer.space))
    }
}
