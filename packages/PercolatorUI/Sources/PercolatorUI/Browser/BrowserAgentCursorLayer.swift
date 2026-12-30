import PercolatorClient
import PercolatorProtocol
import SwiftUI

/// The agent's cursor over a page (#1682), on This Mac, a remote Mac and iOS. Drawn by the viewer: never part of the page or of
/// an agent's screenshot, and it takes no clicks. A leaf view: an agent's actions never re-run the tab's body.
public struct BrowserAgentCursorLayer: View {
    private let key: BrowserTabKey
    private let store: DaemonStore
    private let geometry: PageNotesGeometry?
    @State private var cursor: BrowserAgentCursor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `geometry`: where the page is drawn, at the viewer's own zoom; nil while there is no picture.
    public init(key: BrowserTabKey, store: DaemonStore, geometry: PageNotesGeometry?) {
        self.init(key: key, store: store, geometry: geometry, cursor: BrowserAgentCursor())
    }

    /// Tests watch their own `cursor`.
    init(key: BrowserTabKey, store: DaemonStore, geometry: PageNotesGeometry?, cursor: BrowserAgentCursor) {
        self.key = key
        self.store = store
        self.geometry = geometry
        _cursor = State(initialValue: cursor)
    }

    /// The daemon says who has the page after the first action, so only an end counts: a cursor may come before its driver.
    private struct Holder: Equatable {
        let held: Bool
        let driven: Bool
    }

    public var body: some View {
        let tab = store.session(key.session)?.browserTabs?.first { $0.id == key.tab }
        BrowserAgentCursorMark(cursor: cursor, geometry: geometry, reduceMotion: reduceMotion)
            .task(id: key) {
                for await pointer in store.browserAgentPointers(for: key.tab) {
                    withAnimation(Self.glide(cursor, to: pointer, reduceMotion: reduceMotion)) {
                        cursor.show(pointer, animated: !reduceMotion)
                    }
                }
            }
            .onChange(of: Holder(held: tab?.held == true, driven: tab?.driver != nil)) { old, new in
                if new.held || (old.driven && !new.driven) { cursor.hide() }
            }
    }

    /// Eased, no spring: it is there when the daemon lets the click go.
    static func glide(_ cursor: BrowserAgentCursor, to pointer: BrowserAgentPointer, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion, cursor.glides(to: pointer) else { return nil }
        return .easeInOut(duration: BrowserAgentPointer.glide / .seconds(1))
    }
}

struct BrowserAgentCursorMark: View {
    let cursor: BrowserAgentCursor
    let geometry: PageNotesGeometry?
    let reduceMotion: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            if let geometry {
                if let ripple = cursor.ripple {
                    let point = geometry.point(of: ripple.pointer)
                    BrowserAgentRipple(reduceMotion: reduceMotion)
                        .id(ripple.id)
                        .offset(x: point.x - BrowserAgentRipple.side / 2, y: point.y - BrowserAgentRipple.side / 2)
                }
                if let pointer = cursor.pointer {
                    let point = geometry.point(of: pointer)
                    BrowserAgentArrow()
                        .opacity(cursor.isShown ? 1 : 0)
                        // Inside the offset, so appearing never slides it.
                        .animation(.easeOut(duration: 0.15), value: cursor.isShown)
                        .offset(x: point.x, y: point.y)
                }
            }
        }
        .clipShape(PageClip(rect: geometry?.clip ?? .zero))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension PageNotesGeometry {
    /// Where the page's fraction is drawn, in the view.
    func point(of pointer: BrowserAgentPointer) -> CGPoint {
        CGPoint(x: display.minX + pointer.x * display.width, y: display.minY + pointer.y * display.height)
    }
}

/// The part of the view the page is drawn in: a zoomed picture's cursor never leaves it.
private struct PageClip: Shape {
    let rect: CGRect
    func path(in _: CGRect) -> Path { Path(rect) }
}

/// An arrow in the accent colour with a white rim, seen on light and dark pages alike. Its tip is the frame's top left corner.
private struct BrowserAgentArrow: View {
    var body: some View {
        ArrowShape()
            .fill(Color.accentColor)
            .stroke(.white, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            .frame(width: 15, height: 22)
            .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
    }

    private struct ArrowShape: Shape {
        func path(in _: CGRect) -> Path {
            Path { path in
                path.addLines([
                    CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 18), CGPoint(x: 4.5, y: 14), CGPoint(x: 7.5, y: 21), CGPoint(x: 10.5, y: 19.7),
                    CGPoint(x: 7.6, y: 13), CGPoint(x: 13.5, y: 13),
                ])
                path.closeSubpath()
            }
        }
    }
}

/// A click's ring, spreading and fading once; under Reduce Motion it only fades.
private struct BrowserAgentRipple: View {
    static let side: CGFloat = 48
    let reduceMotion: Bool
    @State private var ended = false

    var body: some View {
        Circle()
            .strokeBorder(Color.accentColor, lineWidth: 3)
            .frame(width: Self.side, height: Self.side)
            .scaleEffect(reduceMotion ? 0.6 : ended ? 1 : 0.2)
            .opacity(ended ? 0 : 0.9)
            .onAppear { withAnimation(.easeOut(duration: 0.5)) { ended = true } }
    }
}
