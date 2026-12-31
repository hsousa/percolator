import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// Where a history swipe's arrow is and how it looks: it follows the fingers in from the page's edge, fills with the accent
/// colour once letting go navigates, and leaves the way it came (or, going on to navigate, fades where it is).
struct BrowserSwipeAppearance: Equatable {
    static let diameter: CGFloat = 36
    /// From the page's edge to the arrow once it is all the way in.
    static let inset: CGFloat = 12

    let isBack: Bool
    /// Letting go now navigates.
    let isArmed: Bool
    /// From its place all the way in; towards the edge it came from.
    let offset: CGFloat
    let scale: CGFloat
    let opacity: Double

    /// `isTracking` false: let go, `swipe` is the last one seen. Reduce Motion: fades in place.
    init(_ swipe: BrowserSwipe, isTracking: Bool, reduceMotion: Bool) {
        let progress = min(1, max(0, swipe.progress))
        isBack = swipe.direction != .forward
        isArmed = progress >= 1
        let away = isTracking ? 1 - progress : (isArmed ? 0 : 1)
        offset = reduceMotion ? 0 : (isBack ? -1 : 1) * away * (Self.diameter + Self.inset)
        scale = reduceMotion || isArmed ? 1 : 0.85 + 0.15 * progress
        opacity = isTracking ? (reduceMotion ? progress : 1) : 0
    }
}

/// The arrow at the page's edge while a two-finger swipe goes back or forward. A leaf view: the swipe's steps re-run only it.
public struct BrowserSwipeIndicator: View {
    let model: BrowserTabModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The last swipe seen, while its arrow leaves.
    @State private var last: BrowserSwipe?

    public init(model: BrowserTabModel) { self.model = model }

    public var body: some View {
        let swipe = model.swipe
        ZStack {
            if let shown = swipe ?? last {
                BrowserSwipeArrow(look: BrowserSwipeAppearance(shown, isTracking: swipe != nil, reduceMotion: reduceMotion))
                    .animation(swipe == nil ? .easeOut(duration: 0.18) : nil, value: swipe == nil)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onChange(of: swipe) { _, new in
            if let new { last = new }
        }
        .sensoryFeedback(.levelChange, trigger: (swipe?.progress ?? 0) >= 1) { _, armed in armed }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct BrowserSwipeArrow: View {
    let look: BrowserSwipeAppearance

    var body: some View {
        Image(systemName: look.isBack ? "chevron.backward" : "chevron.forward")
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(look.isArmed ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
            .frame(width: BrowserSwipeAppearance.diameter, height: BrowserSwipeAppearance.diameter)
            .background {
                Circle().fill(.regularMaterial)
                Circle().fill(.tint).opacity(look.isArmed ? 1 : 0)
            }
            .overlay { Circle().strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.2), radius: 4, y: 1)
            .animation(.easeOut(duration: 0.12), value: look.isArmed)
            .scaleEffect(look.scale)
            .offset(x: look.offset)
            .opacity(look.opacity)
            .padding(.horizontal, BrowserSwipeAppearance.inset)
            .frame(maxWidth: .infinity, alignment: look.isBack ? .leading : .trailing)
    }
}
