import Foundation

/// Where a clicked transcript link goes (`LinkClickRoute`, ADR 0007), the one path for SwiftUI link runs
/// (`LinkPreviewsModifier`) and drawn rows (#739): web links to the previewer with the ⌘ state, files to their preview
/// tab or the host's default-app gate, `mailto:` (and web without a previewer) to the system, every other scheme to the
/// system only once the person accepts the ask.
@MainActor struct LinkOpener {
    let previewer: LinkPreviewer?
    let files: TranscriptFiles?
    /// The system's open: SwiftUI's inherited `openURL`, a drawn row's `NSWorkspace`.
    let inherited: @MainActor (URL) -> Void
    /// The ask before a non-web link: true opens it.
    let confirm: @MainActor (URL) async -> Bool

    static let ask: @MainActor (URL) async -> Bool = { await LinkAsk.confirm(.link($0, app: LinkAsk.appName(toOpen: $0))) }

    /// Opens `url` per its route; returns the route taken.
    @discardableResult
    func open(_ url: URL, commandDown: Bool) -> LinkClickRoute {
        let route = LinkClickRoute.route(url, commandDown: commandDown, hasPreviewer: previewer != nil, opensFiles: files != nil)
        switch route {
        case .open(let url, let commandDown): previewer?.open(url, commandDown)
        case .openFile(let path): files?.openFile(path)
        case .passThrough: inherited(url)
        case .ask(let url):
            Task { [confirm, inherited] in
                if await confirm(url) { inherited(url) }
            }
        case .localFile(let url): files?.openLocal?(url)
        case .ignore: break
        }
        return route
    }
}

extension LinkClickRoute {
    /// Whether taking it drops a shown preview card (it leaves the transcript or asks first).
    var dismissesCard: Bool {
        switch self {
        case .open, .openFile, .ask, .localFile: true
        case .passThrough, .ignore: false
        }
    }
}
