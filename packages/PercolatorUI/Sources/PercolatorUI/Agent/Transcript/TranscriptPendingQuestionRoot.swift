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
        PendingQuestionRow(pending: pending, host: host)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: Double.self) { $0.size.height } action: { report($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .environment(\.questionPointer, pointer)
            .coordinateSpace(.named(QuestionPointer.space))
    }
}
