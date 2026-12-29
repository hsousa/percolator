import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import Percolator_Dev

/// The region cards' resize handles (#1501): the pointer holds the gutter's centre, so the card it resizes starts half a
/// gutter past it and a drag starts without a jump.
@Suite(.timeLimit(.minutes(1))) struct RegionCardTests {
    @Test func aHandleHeldAtItsCentrePutsTheCardHalfAGutterPastThePointer() {
        #expect(RegionCard.cardEdge(forHandleAt: 400) == 400 + RegionCard.gutter / 2)
    }

    /// Side: the card's leading edge, where `SideRegionWidth` sizes it from, sits half a gutter right of the pointer.
    @Test func aSideDragSizesTheCardFromTheGuttersFarEdge() {
        let total: CGFloat = 1000
        let pointer: CGFloat = 600
        let fraction = SideRegionWidth.fraction(forDragX: RegionCard.cardEdge(forHandleAt: pointer), total: total)
        let width = SideRegionWidth.width(fraction: fraction, total: total)
        #expect(abs(total - width - (pointer + RegionCard.gutter / 2)) < 0.001)
    }
}

/// The cards' corners by the window's follow its radius, whatever macOS makes it; the others keep the cards' own.
/// Forced radii: at today's (16, minus the 6 pt gutter) a fixed 10 would pass too.
@MainActor @Suite(.timeLimit(.minutes(1))) struct RegionCardCornerTests {
    private static let size = NSSize(width: 800, height: 500)

    @Test func aCardFollowsTheWindowsCornerInsideASplitView() async throws {
        let picture = try await picture(of: split(windowRadius: 36))
        #expect(abs(picture.radius(right: true, bottom: true) - (36 - RegionCard.gutter)) < 2.5)
        #expect(abs(picture.radius(right: true, bottom: false) - RegionCard.cornerRadius) < 2.5)
        // Beside the open sidebar: not the window's corner.
        #expect(abs(picture.radius(right: false, bottom: true) - RegionCard.cornerRadius) < 2.5)
    }

    /// Sidebar hidden: the card meets the window's leading edge, so that corner is the window's too.
    @Test func theLeadingCornerFollowsTheWindowOnceTheSidebarIsHidden() async throws {
        let picture = try await picture(of: split(collapsed: true) { Color.red.regionCard().regionGutters() }
            .environment(\.windowCornerRadius, 36))
        #expect(abs(picture.radius(right: false, bottom: true) - (36 - RegionCard.gutter)) < 2.5)
    }

    @Test func aSquareWindowLeavesTheCardsOwnRadius() async throws {
        let picture = try await picture(of: split(windowRadius: 0))
        #expect(abs(picture.radius(right: true, bottom: true) - RegionCard.cornerRadius) < 2.5)
    }

    /// #1679: the glow around a page an agent drives follows the card's corners it reaches, and only those.
    @Test(arguments: [false, true])
    func theAgentGlowFollowsTheCardsCorners(inspectorBelow: Bool) async throws {
        let window = show(split {
            VStack(spacing: 0) {
                Color.red.frame(height: 60)
                BrowserAgentGlow(reduceMotion: true)
                if inspectorBelow { Color.red.frame(height: 120) }
            }
            .regionCard().regionGutters()
        }.environment(\.windowCornerRadius, 36))
        defer { window.close() }
        let expected = inspectorBelow ? RectangleCornerRadii()
            : RectangleCornerRadii(bottomLeading: RegionCard.cornerRadius, bottomTrailing: 36 - RegionCard.gutter)
        var seen: RectangleCornerRadii?
        _ = await waitFor(every: .milliseconds(50)) {
            guard let content = window.contentView else { return false }
            seen = Self.views(BrowserAgentGlowView.self, in: content).first?.corners
            return seen == expected
        }
        #expect(seen == expected)
    }

    @Test func theWindowsRadiusReachesTheColumns() async throws {
        let read = Read()
        let window = show(
            split { RadiusProbe(read: read) }.readsWindowCorners())
        defer { window.close() }
        #expect(await waitFor { read.radius > 0 })
    }

    /// One surface (#1560): a single glass over the whole window, whatever the sidebar does.
    @Test(arguments: [false, true])
    func oneGlassCoversTheWholeWindow(collapsed: Bool) async throws {
        let window = show(split(collapsed: collapsed) { Color.clear }.background { WindowChrome().ignoresSafeArea() })
        defer { window.close() }
        #expect(await waitFor(every: .milliseconds(50)) {
            guard let content = window.contentView else { return false }
            let glasses = Self.views(NSGlassEffectView.self, in: content)
            return glasses.count == 1 && glasses[0].convert(glasses[0].bounds, to: content).size == content.bounds.size
        })
    }

    /// Regular glass is brighter than the system sidebar's, and more so in dark: the tint follows the appearance (#1560).
    @Test func theGlassIsTonedDownMoreInDark() async throws {
        let window = show(WindowChrome())
        defer { window.close() }
        let content = try #require(window.contentView)
        #expect(await waitFor { !Self.views(NSGlassEffectView.self, in: content).isEmpty })
        let tint = try #require(Self.views(NSGlassEffectView.self, in: content).first?.tintColor)
        func alpha(_ name: NSAppearance.Name) throws -> CGFloat {
            var alpha: CGFloat = 0
            try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance { alpha = tint.cgColor.alpha }
            return alpha
        }
        let (light, dark) = (try alpha(.aqua), try alpha(.darkAqua))
        #expect(light > 0)
        #expect(dark > light)
    }

    private static func views<V: NSView>(_ type: V.Type, in view: NSView) -> [V] {
        (view as? V).map { [$0] } ?? view.subviews.flatMap { views(type, in: $0) }
    }

    private final class Read { var radius: CGFloat = 0 }

    private struct RadiusProbe: View {
        let read: Read
        @Environment(\.windowCornerRadius) private var radius
        var body: some View { Color.clear.onChange(of: radius, initial: true) { read.radius = radius } }
    }

    private func split(windowRadius: CGFloat) -> some View {
        split { Color.red.regionCard().regionGutters() }
            .environment(\.windowCornerRadius, windowRadius)
    }

    private func split(collapsed: Bool = false, @ViewBuilder detail: () -> some View) -> some View {
        let scene = SceneModel()
        scene.state.sidebarCollapsed = collapsed
        return ShellSplit(scene: scene) { Color.clear } detail: { detail() }
    }

    private func show(_ view: some View) -> TestWindow {
        let window = TestWindow(size: Self.size, styleMask: [.titled, .fullSizeContentView])
        window.contentView = NSHostingView(rootView: view)
        window.setContentSize(Self.size)
        window.show()
        return window
    }

    /// The view as drawn once its card stands (the split view lays out over a few passes).
    private func picture(of view: some View) async throws -> CardPicture {
        let window = show(view)
        defer { window.close() }
        var last: CardPicture?
        _ = await waitFor(every: .milliseconds(50)) {
            guard let content = window.contentView, let now = CardPicture(content) else { return false }
            defer { last = now }
            return now.card.width > 100 && now == last
        }
        return try #require(last)
    }
}

/// A red card in a drawn view: its bounds, and its corners' radii read off the 45° inset of each curve.
private struct CardPicture: Equatable {
    private let red: [Bool]
    private let width: Int
    private let height: Int
    private let scale: CGFloat
    let card: CGRect

    @MainActor init?(_ view: NSView) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        width = rep.pixelsWide
        height = rep.pixelsHigh
        scale = CGFloat(rep.pixelsWide) / view.bounds.width
        // Into plain RGBA bytes: `colorAt` for every pixel takes seconds.
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let image = rep.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB), let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var red = [Bool](repeating: false, count: width * height)
        var (left, right, top, bottom) = (width, -1, height, -1)
        for index in red.indices where bytes[index * 4] > 150 && bytes[index * 4 + 1] < 115 && bytes[index * 4 + 3] > 128 {
            red[index] = true
            (left, right) = (min(left, index % width), max(right, index % width))
            (top, bottom) = (min(top, index / width), max(bottom, index / width))
        }
        self.red = red
        card = right < 0 ? .zero : CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
    }

    func radius(right: Bool, bottom: Bool) -> CGFloat {
        let x = right ? Int(card.maxX) - 1 : Int(card.minX)
        let y = bottom ? Int(card.maxY) - 1 : Int(card.minY)
        var step = 0
        while step < 200, !red[(y + (bottom ? -step : step)) * width + x + (right ? -step : step)] { step += 1 }
        return CGFloat(step) / scale / (1 - 1 / 2.0.squareRoot())
    }
}
