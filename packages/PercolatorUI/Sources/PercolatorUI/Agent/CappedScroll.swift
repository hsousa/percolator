import SwiftUI

/// Content at its own height up to `maxHeight`, scrolling once it is taller (#583); nil = never capped. The height is
/// fixed (`fixedSize`, like `QuestionPreviewBox`), so a short surface squeezes the flexible transcript above, never this
/// content: text here never truncates.
struct CappedScroll<Content: View>: View {
    /// Room inside the clip for focus rings and borders at the content's edges; the outer padding cancels it out.
    private static var ringRoom: CGFloat { 4 }

    let maxHeight: Double?
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.vertical) { content }
            .contentMargins(Self.ringRoom, for: .scrollContent)
            .scrollBounceBehavior(.basedOnSize)
            .padding(-Self.ringRoom)
            // Takes the width it is offered: a vertical ScrollView's ideal width is its content's, a long `Text` on one
            // line, which widened the whole agent surface past its window.
            .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity)
            .frame(maxHeight: maxHeight.map { CGFloat($0) })
            .fixedSize(horizontal: false, vertical: true)
    }
}
