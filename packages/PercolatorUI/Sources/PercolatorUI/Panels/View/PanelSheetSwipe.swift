import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Swiping a sheet away while `refused` leaves it up and calls `attempted` (a detail's sheet asks about its typed values).
/// SwiftUI only refuses the swipe, and its `dismissalConfirmationDialog` (iOS 27) lets a sheet go without asking, so the
/// attempt comes from UIKit's presentation delegate.
struct PanelSheetSwipe: ViewModifier {
    let refused: Bool
    let attempted: () -> Void

    func body(content: Content) -> some View {
        content
            .interactiveDismissDisabled(refused)
            #if os(iOS)
            .background { PanelSheetAttempt(attempted: attempted).frame(width: 0, height: 0).accessibilityHidden(true) }
            #endif
    }
}

#if os(iOS)
private struct PanelSheetAttempt: UIViewControllerRepresentable {
    let attempted: () -> Void

    func makeUIViewController(context: Context) -> PanelSheetAttemptController { PanelSheetAttemptController() }
    func updateUIViewController(_ controller: PanelSheetAttemptController, context: Context) {
        controller.listener.attempted = attempted
        controller.listen()
    }
}

final class PanelSheetAttemptController: UIViewController {
    let listener = PanelSheetDelegate()

    override func viewIsAppearing(_ animated: Bool) {
        super.viewIsAppearing(animated)
        listen()
    }

    /// Again on each update: SwiftUI may set its own delegate back.
    func listen() {
        var root: UIViewController = self
        while let parent = root.parent { root = parent }
        guard root !== self, root.presentingViewController != nil, let sheet = root.presentationController, sheet.delegate !== listener
        else { return }
        listener.next = sheet.delegate
        sheet.delegate = listener
    }
}

/// In front of SwiftUI's own delegate, which still gets every call.
final class PanelSheetDelegate: NSObject, UIAdaptivePresentationControllerDelegate {
    var attempted: () -> Void = {}
    /// UIKit asks on the main thread only.
    nonisolated(unsafe) weak var next: (any UIAdaptivePresentationControllerDelegate)?

    func presentationControllerDidAttemptToDismiss(_ presentationController: UIPresentationController) {
        next?.presentationControllerDidAttemptToDismiss?(presentationController)
        attempted()
    }

    override func responds(to selector: Selector!) -> Bool {
        super.responds(to: selector) || next?.responds(to: selector) == true
    }

    override func forwardingTarget(for selector: Selector!) -> Any? {
        next?.responds(to: selector) == true ? next : super.forwardingTarget(for: selector)
    }
}
#endif
