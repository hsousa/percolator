import SwiftUI

/// A spinner that appears only if it is still wanted after `delay`: a load that finishes quickly (a session switch
/// re-attaching its stream) never flashes one.
public struct DelayedProgressView: View {
    /// Long enough to hide a local re-attach, short enough that a real wait still shows feedback.
    public static let defaultDelay: Duration = .milliseconds(300)

    let delay: Duration
    @State private var visible = false

    public init(delay: Duration = DelayedProgressView.defaultDelay) {
        self.delay = delay
    }

    public var body: some View {
        ProgressView()
            .opacity(visible ? 1 : 0)
            .task {
                try? await Task.sleep(for: delay)
                if !Task.isCancelled { visible = true }
            }
    }
}
