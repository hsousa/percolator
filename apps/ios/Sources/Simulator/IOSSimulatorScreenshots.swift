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

    struct SheetNotShown: LocalizedError {
        var errorDescription: String? { String(localized: "The share sheet couldn’t be shown. Try again.") }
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
            try await Self.share(png, named: SimulatorScreenshotFlow.fileName(at: now), over: window)
            return nil
        }
    }

    func reveal(_ url: URL) {}

    /// The PNG as a named file in the share sheet (a name the person sees in Files/AirDrop), removed once the sheet is
    /// gone. Ends when the sheet does (an inner activity cancelled leaves it up), once; throws when it can't be shown.
    private static func share(_ png: Data, named name: String, over window: UIWindow?) async throws {
        guard let presenter = topViewController(in: window), !presenter.isBeingDismissed else { throw SheetNotShown() }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: name)
        try png.write(to: file)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            let once = Once(done)
            let sheet = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            sheet.completionWithItemsHandler = { activity, completed, _, _ in
                // An activity with its own UI that was cancelled returns to the sheet: not the end yet.
                guard completed || activity == nil else { return }
                MainActor.assumeIsolated { once.resume() }
            }
            if let popover = sheet.popoverPresentationController {
                popover.sourceView = presenter.view
                popover.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.maxY, width: 0, height: 0)
                popover.permittedArrowDirections = .down
            }
            presenter.present(sheet, animated: true)
            // UIKit refuses a presentation (another one under way) without calling the handler.
            if sheet.presentingViewController == nil { once.resume(throwing: SheetNotShown()) }
        }
    }

    /// The window's topmost presented controller.
    private static func topViewController(in window: UIWindow?) -> UIViewController? {
        var top = window?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    /// Resumes its continuation the first time only.
    @MainActor private final class Once {
        private var continuation: CheckedContinuation<Void, any Error>?
        init(_ continuation: CheckedContinuation<Void, any Error>) { self.continuation = continuation }

        func resume(throwing error: (any Error)? = nil) {
            guard let continuation else { return }
            self.continuation = nil
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }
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
