#if os(macOS)
import AppKit
#endif
import Observation
import PercolatorClient
import SwiftUI

/// What a click on a transcript or previewed-Markdown link does (#521, ADR 0007): a web link goes to the host's open (which
/// decides by the ⌘ state, plain or flipped), or the system's without a previewer; a file (`TranscriptFileLinks`, #477)
/// opens its preview tab when the host can; `mailto:` opens; any other `file:` URL goes to the host's default-app gate
/// (plain documents only, it asks itself); every other scheme asks first. Paths the host can't open, refused paths and
/// fragments do nothing: nothing reaches the system's open unasked.
enum LinkClickRoute: Equatable {
    case open(URL, commandDown: Bool)
    case openFile(String)
    /// The inherited `openURL` (the system's).
    case passThrough
    /// Ask (`LinkAskPrompt.link`), then the inherited `openURL`.
    case ask(URL)
    /// The host's default-app gate (`TranscriptFiles.openLocal`); none: nothing.
    case localFile(URL)
    case ignore

    static func route(_ url: URL, commandDown: Bool, hasPreviewer: Bool, opensFiles: Bool) -> LinkClickRoute {
        let scheme = url.scheme?.lowercased()
        if scheme == "https" || scheme == "http" {
            return hasPreviewer ? .open(url, commandDown: commandDown) : .passThrough
        }
        if opensFiles, namesFile(scheme), let path = TranscriptFileLinks.path(ofLink: url) { return .openFile(path) }
        switch scheme {
        case nil, TranscriptFileLinks.scheme: return .ignore
        case "file": return .localFile(url)
        case "mailto": return .passThrough
        default: return .ask(url)
        }
    }

    /// Whether a link with `scheme` can name a file: none, `file:`, `percolator-file:`, or a file name read as one
    /// (`spec.md:12`); never an app's scheme (`tel:123` isn't the file `tel`).
    private static func namesFile(_ scheme: String?) -> Bool {
        guard let scheme else { return true }
        return scheme == "file" || scheme == TranscriptFileLinks.scheme || scheme.contains(".")
    }
}

extension View {
    /// Click handling for every link in this subtree (markdown `Text` link runs, `MarkdownTableView` cells): put once on a
    /// cell's root, keyed by the cell's item (`item`), so a recycled cell drops the card it showed. File links open through
    /// `files` (#477). Nil previewer: no cards, web links open through the system; links still route (`LinkClickRoute`).
    func linkPreviews(_ previewer: LinkPreviewer?, files: TranscriptFiles?, item: String) -> some View {
        modifier(LinkPreviewsModifier(previewer: previewer, files: files, item: item))
    }
}

/// One cell's card: which link it shows, where, and its outcome. `pointer` and `size` change on every mouse move or
/// layout and only a click reads them, so they aren't observed.
@MainActor @Observable final class LinkPreviewPresentation {
    private(set) var presented: URL?
    private(set) var anchor = CGPoint.zero
    var outcome: LinkPreviewCache.Outcome?
    @ObservationIgnored var pointer: CGPoint?
    @ObservationIgnored var size = CGSize.zero
    @ObservationIgnored private var itemID: String?

    /// The card for `url` at the pointer (top centre without one: keyboard or VoiceOver activation), starting from the
    /// cache's outcome so a replaced card never shows the previous link's.
    func present(_ url: URL, cached: LinkPreviewCache.Outcome?) {
        anchor = Self.anchor(pointer: pointer, size: size)
        outcome = cached
        presented = url
    }

    func dismiss() { presented = nil }

    /// The cell now shows `id`: a different item drops the card.
    func item(_ id: String) {
        guard id != itemID else { return }
        itemID = id
        presented = nil
        outcome = nil
    }

    static func anchor(pointer: CGPoint?, size: CGSize) -> CGPoint {
        pointer ?? CGPoint(x: size.width / 2, y: 0)
    }
}

struct LinkPreviewsModifier: ViewModifier {
    let previewer: LinkPreviewer?
    let files: TranscriptFiles?
    let item: String
    /// The ask before a non-web link (a test seam): true opens it.
    var confirm: @MainActor (URL) async -> Bool = { await LinkAsk.confirm(.link($0, app: LinkAsk.appName(toOpen: $0))) }
    /// ⌘ held when the link's action runs (a test seam).
    var commandDown: @MainActor () -> Bool = {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.command)
        #else
        false
        #endif
    }

    @Environment(\.openURL) private var inherited
    @State private var state: LinkPreviewPresentation

    init(
        previewer: LinkPreviewer?, files: TranscriptFiles? = nil, item: String,
        state: LinkPreviewPresentation = LinkPreviewPresentation(), commandDown: (@MainActor () -> Bool)? = nil,
        confirm: (@MainActor (URL) async -> Bool)? = nil
    ) {
        if let confirm { self.confirm = confirm }
        self.previewer = previewer
        self.files = files
        self.item = item
        if let commandDown { self.commandDown = commandDown }
        self.state = state
    }

    func body(content: Content) -> some View {
        if let previewer {
            content
                .onContinuousHover(coordinateSpace: .local) { phase in
                    switch phase {
                    case .active(let point): state.pointer = point
                    case .ended: state.pointer = nil
                    }
                }
                .onGeometryChange(for: CGSize.self) { $0.size } action: { state.size = $0 }
                .environment(\.openURL, OpenURLAction { url in handle(url, previewer: previewer) })
                .environment(\.linkHoverDestination, previewer.hover)
                .popover(
                    isPresented: isPresented,
                    attachmentAnchor: .rect(.rect(CGRect(origin: state.anchor, size: CGSize(width: 1, height: 1)))),
                    arrowEdge: .bottom
                ) {
                    if let presented = state.presented {
                        LinkPreviewCard(
                            model: .make(state.outcome, url: presented, hostName: previewer.hostName, now: .now, locale: .current),
                            isLoading: state.outcome == nil,
                            onOpen: {
                                state.dismiss()
                                previewer.open(presented, false)
                            }
                        )
                        #if os(macOS)
                        .onExitCommand { state.dismiss() }
                        #endif
                    }
                }
                .task(id: state.presented) { await load(previewer) }
                #if os(macOS)
                .background(ScrollDismissal(isActive: state.presented != nil) { state.dismiss() })
                #endif
                .onChange(of: item, initial: true) { _, id in state.item(id) }
        } else {
            content.environment(\.openURL, OpenURLAction { url in handle(url, previewer: nil) })
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { state.presented != nil }, set: { if !$0 { state.dismiss() } })
    }

    private func handle(_ url: URL, previewer: LinkPreviewer?) -> OpenURLAction.Result {
        switch LinkClickRoute.route(url, commandDown: commandDown(), hasPreviewer: previewer != nil, opensFiles: files != nil) {
        case .open(let url, let commandDown):
            state.dismiss()
            previewer?.open(url, commandDown)
        case .openFile(let path):
            state.dismiss()
            files?.openFile(path)
        case .passThrough:
            inherited(url)
        case .ask(let url):
            state.dismiss()
            Task { [confirm, inherited] in
                if await confirm(url) { inherited(url) }
            }
        case .localFile(let url):
            state.dismiss()
            files?.openLocal?(url)
        case .ignore:
            break
        }
        return .handled
    }

    /// The card's outcome for the presented link: cached at once, else the lookup's, dropped once dismissed or replaced.
    private func load(_ previewer: LinkPreviewer) async {
        guard let url = state.presented else { return }
        await LinkPreviewLoad.load(
            url, cached: previewer.cached, lookup: previewer.lookup,
            isWanted: { !Task.isCancelled && state.presented == url }, emit: { state.outcome = $0 }
        )
    }
}
