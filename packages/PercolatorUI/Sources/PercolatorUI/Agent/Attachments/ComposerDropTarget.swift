#if os(macOS)
import AppKit
import PercolatorClient
import SwiftUI

/// Files and images dropped anywhere on the composer attach (#130), over the text too. AppKit sends a drag to the
/// frontmost view under the pointer registered for one of its types (`_hitTest:dragTypes:`, not `hitTest(_:)`); the
/// field's editor registers file URLs, URLs and images and would insert a dropped file's path, and SwiftUI's
/// `dropDestination` view lies behind the field. So this view, laid over the whole composer, registers file URLs and
/// image types (`AttachmentDropItem.imageTypes`): those drags are its. It never takes a click (`hitTest` → nil). A plain
/// text or web-link drag never comes here (types not registered): the field has it.
struct ComposerDropTarget: NSViewRepresentable {
    var isEnabled: Bool
    let onTargeted: @MainActor (Bool) -> Void
    let onDrop: @MainActor (AttachmentDropItem.Dropped) -> Void

    func makeNSView(context: Context) -> DropView { DropView() }

    func updateNSView(_ view: DropView, context: Context) {
        view.isEnabled = isEnabled
        view.onTargeted = onTargeted
        view.onDrop = onDrop
    }

    final class DropView: NSView {
        /// Who has the drag now: the composer (attaches, ring shown); the drag destination under this view, for a drag
        /// that isn't the composer's (rich text with a picture of itself: the field's own text drop), re-found as the
        /// pointer moves; or nobody (a file drag on a disabled composer, a declined drag over nothing that takes it).
        enum Target {
            case composer
            case forwarded(NSDraggingDestination)
            case none

            func isSame(as other: Target) -> Bool {
                switch (self, other) {
                case (.composer, .composer), (.none, .none): true
                case (.forwarded(let mine), .forwarded(let theirs)): mine === theirs
                default: false
                }
            }
        }

        var isEnabled = true
        var onTargeted: @MainActor (Bool) -> Void = { _ in }
        var onDrop: @MainActor (AttachmentDropItem.Dropped) -> Void = { _ in }
        private(set) var target = Target.none

        override init(frame: NSRect) {
            super.init(frame: frame)
            registerForDraggedTypes([.fileURL] + AttachmentDropItem.imageTypes)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        /// The operation the composer answers: copy when the source allows it, else generic, else none.
        static func operation(for mask: NSDragOperation) -> NSDragOperation {
            if mask.contains(.copy) { return .copy }
            if mask.contains(.generic) { return .generic }
            return []
        }

        /// Who should have `info` now (types only; no bytes read).
        func resolve(_ info: NSDraggingInfo) -> Target {
            if AttachmentDropItem.kind(on: info.draggingPasteboard) != .none { return isEnabled ? .composer : .none }
            return destinationBelow(info.draggingLocation).map { .forwarded($0) } ?? .none
        }

        /// The drag destination under this view at `windowPoint`: the deepest view the window's hit test finds (this one
        /// is transparent to it) or its nearest ancestor, registered for drags.
        func destinationBelow(_ windowPoint: NSPoint) -> NSDraggingDestination? {
            guard let content = window?.contentView else { return nil }
            var view = content.hitTest(content.superview?.convert(windowPoint, from: nil) ?? windowPoint)
            while let candidate = view, candidate !== self {
                if !candidate.registeredDraggedTypes.isEmpty, let destination = (candidate as AnyObject) as? NSDraggingDestination {
                    return destination
                }
                view = candidate.superview
            }
            return nil
        }

        /// Hands the drag to `next`: the old target leaves (forwarded: `draggingExited`; composer: ring off), the new one
        /// enters (forwarded: `draggingEntered`; composer: ring on).
        private func move(to next: Target, _ info: NSDraggingInfo) -> NSDragOperation {
            leave(info)
            target = next
            switch next {
            case .composer:
                onTargeted(true)
                return Self.operation(for: info.draggingSourceOperationMask)
            case .forwarded(let destination): return destination.draggingEntered?(info) ?? []
            case .none: return []
            }
        }

        private func leave(_ info: NSDraggingInfo?) {
            switch target {
            case .composer: onTargeted(false)
            case .forwarded(let destination): destination.draggingExited?(info)
            case .none: break
            }
            target = .none
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            target = .none
            return move(to: resolve(sender), sender)
        }

        override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
            let next = resolve(sender)
            guard next.isSame(as: target) else { return move(to: next, sender) }
            switch target {
            case .composer: return Self.operation(for: sender.draggingSourceOperationMask)
            case .forwarded(let destination): return destination.draggingUpdated?(sender) ?? []
            case .none: return []
            }
        }

        override func draggingExited(_ sender: NSDraggingInfo?) { leave(sender) }

        override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
            switch target {
            case .composer: true
            case .forwarded(let destination): destination.prepareForDragOperation?(sender) ?? true
            case .none: false
            }
        }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            switch target {
            case .composer:
                onTargeted(false)
                let dropped = AttachmentDropItem.dropped(on: sender.draggingPasteboard)
                guard isEnabled, !dropped.items.isEmpty || dropped.skippedFolders else { return false }
                onDrop(dropped)
                return !dropped.items.isEmpty
            case .forwarded(let destination): return destination.performDragOperation?(sender) ?? false
            case .none: return false
            }
        }

        override func concludeDragOperation(_ sender: NSDraggingInfo?) {
            if case .forwarded(let destination) = target { destination.concludeDragOperation?(sender) }
        }

        override func draggingEnded(_ sender: NSDraggingInfo) {
            switch target {
            case .composer: onTargeted(false)
            case .forwarded(let destination): destination.draggingEnded?(sender)
            case .none: break
            }
            target = .none
        }
    }
}
#endif
