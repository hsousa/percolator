#if os(macOS)
import AppKit
#endif
import Observation
import PercolatorClient
import SwiftUI

/// What a click on a transcript link does: a web link previews (⌘ held: opens at once); anything else, or no previewer,
/// goes to the inherited `openURL`.
enum LinkClickRoute: Equatable {
    case preview(URL)
    case open(URL)
    case passThrough

    static func route(_ url: URL, commandDown: Bool, hasPreviewer: Bool) -> LinkClickRoute {
        guard hasPreviewer, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return .passThrough }
        return commandDown ? .open(url) : .preview(url)
    }
}

extension View {
    /// Click-to-preview for every link in this subtree (markdown `Text` link runs, `MarkdownTableView` cells): put once on a
    /// cell's root, keyed by the cell's item (`item`), so a recycled cell drops the card it showed. Nil previewer: no-op,
    /// links open as before.
    func linkPreviews(_ previewer: LinkPreviewer?, item: String) -> some View {
        modifier(LinkPreviewsModifier(previewer: previewer, item: item))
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
    let item: String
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
        previewer: LinkPreviewer?, item: String, state: LinkPreviewPresentation = LinkPreviewPresentation(),
        commandDown: (@MainActor () -> Bool)? = nil
    ) {
        self.previewer = previewer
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
                                previewer.open(presented)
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
            content
        }
    }

    private var isPresented: Binding<Bool> {
        Binding(get: { state.presented != nil }, set: { if !$0 { state.dismiss() } })
    }

    private func handle(_ url: URL, previewer: LinkPreviewer) -> OpenURLAction.Result {
        switch LinkClickRoute.route(url, commandDown: commandDown(), hasPreviewer: true) {
        case .preview(let url):
            state.present(url, cached: previewer.cached(url))
        case .open(let url):
            state.dismiss()
            previewer.open(url)
        case .passThrough:
            inherited(url)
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
