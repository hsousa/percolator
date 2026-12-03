import PercolatorUI
import SwiftUI
import UIKit

/// Whether the window the presenter sits in presents anything (its controllers' `presentedViewController`).
@MainActor final class WindowPresentationProbe {
    weak var view: UIView?

    var windowPresents: Bool {
        guard let root = view?.window?.rootViewController else { return true }
        return Self.presents(root)
    }

    private static func presents(_ controller: UIViewController) -> Bool {
        controller.presentedViewController != nil || controller.children.contains(where: presents)
    }

    struct Anchor: UIViewRepresentable {
        let probe: WindowPresentationProbe

        func makeUIView(context: Context) -> UIView {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.isAccessibilityElement = false
            probe.view = view
            return view
        }

        func updateUIView(_ view: UIView, context: Context) { probe.view = view }
    }
}

extension View {
    /// The approval sheets' content insets (person approvals): clear of the sheet's rounded corners and the
    /// grabber, which a plain `Spacing.xl` all round wasn't (the first line sat on the corner's curve).
    func approvalSheetInsets() -> some View {
        padding(.horizontal, Spacing.xxl)
            .padding(.top, Spacing.xxl + Spacing.m)
            .padding(.bottom, Spacing.xl)
    }
}
