import SwiftUI
import UIKit

/// Behind a List: while `isShown`, the navigation bar and the bottom bar follow that List's scrolling (#1582). With
/// several spaces there are several Lists, and left alone the bars pick any one, a parked one too: the rows then run
/// unfaded under the bar.
struct BarScrollView: UIViewRepresentable {
    let isShown: Bool

    func makeUIView(context: Context) -> Anchor { Anchor() }

    func updateUIView(_ view: Anchor, context: Context) {
        view.isShown = isShown
        view.setNeedsLayout()
    }

    static func dismantleUIView(_ view: Anchor, coordinator: ()) { view.release() }

    final class Anchor: UIView {
        private static let edges: NSDirectionalRectEdge = [.top, .bottom]
        var isShown = false
        private weak var list: UIScrollView?

        /// Once everything around it is in place.
        override func layoutSubviews() {
            super.layoutSubviews()
            guard isShown, window != nil else { return }
            list = nextList()
            guard let list else { return }
            for controller in controllers where controller.contentScrollView(for: .top) !== list {
                controller.setContentScrollView(list, for: Self.edges)
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            setNeedsLayout()
        }

        /// The List goes: nothing may keep following it.
        func release() {
            guard let list else { return }
            for controller in controllers where controller.contentScrollView(for: .top) === list {
                controller.setContentScrollView(nil, for: Self.edges)
            }
        }

        /// From here up to the navigation controller, which asks the one it shows.
        private var controllers: [UIViewController] {
            sequence(first: self as UIResponder, next: \.next).prefix { !($0 is UINavigationController) }.compactMap { $0 as? UIViewController }
        }

        /// The List this is behind: the first after it in the view tree (SwiftUI lays a background and its content, and
        /// other Lists too, side by side) that is where this is: another space's is beside it or parked.
        private func nextList() -> UIScrollView? {
            var view: UIView = self
            while let parent = view.superview {
                for sibling in parent.subviews.drop(while: { $0 !== view }).dropFirst() {
                    if let list = Self.list(in: sibling), isHere(list) { return list }
                }
                view = parent
            }
            return nil
        }

        private func isHere(_ list: UIScrollView) -> Bool {
            let mine = convert(bounds, to: nil), other = list.convert(list.bounds, to: nil)
            return mine.minX < other.maxX - 1 && other.minX < mine.maxX - 1
        }

        private static func list(in view: UIView) -> UIScrollView? {
            if let list = view as? UICollectionView { return list }
            for subview in view.subviews { if let list = list(in: subview) { return list } }
            return nil
        }
    }
}
