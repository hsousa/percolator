import Observation
import SwiftUI

/// Where the link under the pointer goes (#535, ADR 0007), like a browser's status bubble: the whole destination
/// (`LinkDestination`, wrapped, never truncated), out of the way of clicks. Terminal (`TerminalLinkHover`) and transcript
/// (`LinkHoverDestination`) both show it at their bottom-leading corner.
struct LinkDestinationBubble: View {
    let destination: String

    var body: some View {
        Text(verbatim: destination)
            .font(.caption.monospaced())
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs)
            .background(.bar, in: RoundedRectangle(cornerRadius: Spacing.s, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Spacing.s, style: .continuous).strokeBorder(.quaternary) }
            .padding(Spacing.s)
            .allowsHitTesting(false)
            .accessibilityIdentifier("link-destination")
    }
}

/// The transcript link under the pointer, for one surface's bubble (one per `LinkPreviewer`). Each prose `Text` reports
/// its own hovered link (`hover(_:by:)`); one the pointer left, or that went away, clears only what it reported.
@MainActor @Observable public final class LinkHoverDestination {
    public private(set) var destination: String?
    @ObservationIgnored private var owner: ObjectIdentifier?

    public init() {}

    func hover(_ url: URL?, by reporter: AnyObject) {
        let id = ObjectIdentifier(reporter)
        if let url {
            owner = id
            show(LinkDestination.text(forTranscriptLink: url))
        } else if owner == id {
            owner = nil
            show(nil)
        }
    }

    private func show(_ text: String?) {
        if text != destination { destination = text }
    }
}

/// The bubble for a surface's `LinkHoverDestination`; reads it in its own body, so a hover change redraws only this.
struct LinkHoverBubbleLayer: View {
    let hover: LinkHoverDestination?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let destination = hover?.destination {
                LinkDestinationBubble(destination: destination).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .animation(Motion.toggle(reduceMotion: reduceMotion), value: hover?.destination)
        .allowsHitTesting(false)
    }
}

private struct LinkHoverDestinationKey: EnvironmentKey {
    static let defaultValue: LinkHoverDestination? = nil
}

extension EnvironmentValues {
    /// Where prose `Text`s report their hovered link (`LinkPreviewsModifier` sets the cell's previewer's); nil: no bubble.
    var linkHoverDestination: LinkHoverDestination? {
        get { self[LinkHoverDestinationKey.self] }
        set { self[LinkHoverDestinationKey.self] = newValue }
    }
}
