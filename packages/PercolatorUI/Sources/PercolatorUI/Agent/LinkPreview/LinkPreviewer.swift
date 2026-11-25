import Foundation
import PercolatorClient
import SwiftUI

/// What a host supplies so transcript links can preview; identity-compared by the transcript table (`!==`), so a host
/// keeps one per agent surface (it carries the window and session a click resolves in), stable for the surface's life.
@MainActor public final class LinkPreviewer {
    /// The host the previews come from, for the card's "via <name>" footer; nil = This Mac (no footer). Read on each
    /// use: the host may be renamed (#974).
    public var hostName: String? { readHostName() }
    private let readHostName: @MainActor () -> String?
    let lookup: @MainActor (URL) async -> LinkPreviewCache.Outcome
    let cached: @MainActor (URL) -> LinkPreviewCache.Outcome?
    /// Opens a clicked web link; the flag is whether ⌘ was held (the host decides what that means).
    let open: @MainActor (URL, _ commandDown: Bool) -> Void
    /// The link under the pointer in this surface (#535); the surface shows it (`LinkHoverBubbleLayer`).
    public let hover = LinkHoverDestination()

    public init(
        hostName: @autoclosure @escaping @MainActor () -> String?, lookup: @escaping @MainActor (URL) async -> LinkPreviewCache.Outcome,
        cached: @escaping @MainActor (URL) -> LinkPreviewCache.Outcome?, open: @escaping @MainActor (URL, _ commandDown: Bool) -> Void
    ) {
        self.readHostName = hostName
        self.lookup = lookup
        self.cached = cached
        self.open = open
    }
}

private struct LinkPreviewerKey: EnvironmentKey {
    static let defaultValue: LinkPreviewer? = nil
}

extension EnvironmentValues {
    /// The host's link previewer; nil: transcript links only open (no preview card on click).
    public var linkPreviewer: LinkPreviewer? {
        get { self[LinkPreviewerKey.self] }
        set { self[LinkPreviewerKey.self] = newValue }
    }
}
