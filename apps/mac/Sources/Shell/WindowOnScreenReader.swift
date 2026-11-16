import AppKit
import SwiftUI

/// Reports whether the window holding it is on screen (#728): visible and not minimized, ordered out, fully covered or
/// in a hidden app (`NSWindow.occlusionState`, re-read on each occlusion change). A zero-size background leaf: it takes
/// no events.
struct WindowOnScreenReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onChange = onChange
    }

    static func dismantleNSView(_ view: ReaderView, coordinator: ()) {
        view.stopObserving()
    }

    final class ReaderView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var observer: (any NSObjectProtocol)?
        private var reported: Bool?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            if let window {
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                }
            }
            // AppKit moves the view during SwiftUI's update: report after it, never write state mid-update.
            Task { @MainActor [weak self] in self?.report() }
        }

        func stopObserving() {
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
        }

        private func report() {
            let onScreen = Self.isOnScreen(window)
            guard onScreen != reported else { return }
            reported = onScreen
            onChange?(onScreen)
        }

        static func isOnScreen(_ window: NSWindow?) -> Bool {
            guard let window else { return false }
            return window.isVisible && !window.isMiniaturized && window.occlusionState.contains(.visible)
        }
    }
}
