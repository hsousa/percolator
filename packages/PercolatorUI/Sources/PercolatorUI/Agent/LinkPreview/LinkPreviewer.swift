import Foundation
import PercolatorClient
import SwiftUI

/// What a host supplies so transcript links can preview; identity-compared by the transcript table (`!==`), so a host
/// keeps one per store and replaces it only when what it reaches changes.
@MainActor public final class LinkPreviewer {
    /// The host the previews come from, for the card's "via <name>" footer; nil = This Mac (no footer).
    public let hostName: String?
    let lookup: @MainActor (URL) async -> LinkPreviewCache.Outcome
    let cached: @MainActor (URL) -> LinkPreviewCache.Outcome?
    let open: @MainActor (URL) -> Void

    public init(
        hostName: String?, lookup: @escaping @MainActor (URL) async -> LinkPreviewCache.Outcome,
        cached: @escaping @MainActor (URL) -> LinkPreviewCache.Outcome?, open: @escaping @MainActor (URL) -> Void
    ) {
        self.hostName = hostName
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
