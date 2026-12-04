import PercolatorUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A simulator tab's screenshots on iOS (#294): Copy puts the PNG on the pasteboard; Save… offers it in the share
/// sheet (Save Image, Files, AirDrop…) over the tab's own window, which keeps no file of ours, so nothing is revealed.
/// No Option-click here.
@MainActor struct IOSSimulatorScreenshots: SimulatorScreenshotPlatform {
    struct NoDirectSave: LocalizedError {
        var errorDescription: String? { String(localized: "Use Save… to keep the screenshot.") }
    }

    /// The tab's window (`WindowReader`), read at the tap.
    let window: WindowBox
    var pasteboard: UIPasteboard = .general

    func copy(_ png: Data) {
        pasteboard.setData(png, forPasteboardType: UTType.png.identifier)
    }

    /// Never offered (no Option key on a touch screen).
    func saveDirectly(_ png: Data, now: Date) throws -> URL { throw NoDirectSave() }

    func saver() -> SimulatorScreenshotSaver {
        let window = window.window
        return { png, now in
            try await IOSShareSheet.share(png, named: SimulatorScreenshotFlow.fileName(at: now), over: window)
            return nil
        }
    }

    func reveal(_ url: URL) {}
}

/// The window a view is in, kept weakly (`WindowReader` fills it).
@MainActor final class WindowBox {
    weak var window: UIWindow?
}

/// A zero-size view that records the window it lands in.
struct WindowReader: UIViewRepresentable {
    let box: WindowBox

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.box = box
        return view
    }

    func updateUIView(_ uiView: ReaderView, context: Context) { uiView.box = box }

    final class ReaderView: UIView {
        weak var box: WindowBox?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let window { box?.window = window }
        }
    }
}
