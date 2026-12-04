import Foundation
import UIKit

/// Offers data as a named file in the system share sheet (a name the person sees in Files/AirDrop) over a window. The
/// file lives in its own temp folder, removed once the sheet is gone (the iOS Share temp-file exception).
@MainActor enum IOSShareSheet {
    struct NotShown: LocalizedError {
        var errorDescription: String? { String(localized: "The share sheet couldn’t be shown. Try again.") }
    }

    /// Writes `data` as `name` in a fresh temp folder; the caller removes the folder.
    static func write(_ data: Data, named name: String) throws -> (folder: URL, file: URL) {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: name)
        do {
            try data.write(to: file)
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return (folder, file)
    }

    /// Ends when the sheet does (an inner activity cancelled leaves it up), once; throws when it can't be shown.
    static func share(_ data: Data, named name: String, over window: UIWindow?) async throws {
        guard let presenter = topViewController(in: window), !presenter.isBeingDismissed else { throw NotShown() }
        let (folder, file) = try write(data, named: name)
        defer { try? FileManager.default.removeItem(at: folder) }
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
            if sheet.presentingViewController == nil { once.resume(throwing: NotShown()) }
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
