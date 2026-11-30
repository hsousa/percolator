#if os(macOS)
import AppKit
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #976: the touch (iOS) sidebar geometry, and that the Mac's stays as `SidebarMetrics` says.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct SidebarGeometryTests {
    @Test func aMacTileOfAnotherSizeKeepsItsProportions() {
        let large = SidebarGeometry.macTile(side: SidebarMetrics.tile * 2)
        #expect(large.tile == 52)
        #expect(large.tileCornerRadius == 14)
        #expect(large.tileSymbolSize == 26)
    }

    @Test func theMacGeometryIsTheSidebarMetrics() {
        let mac = SidebarGeometry.mac
        #expect(mac.tile == 26 && mac.glyph == 14 && mac.sessionMinHeight == 32 && mac.sessionLineHeight == 20)
        for leading in [0, SidebarMetrics.headerHorizontalPadding] {
            #expect(mac.nameInset(projectLeading: leading) == SidebarMetrics.nameInset(projectLeading: leading))
            #expect(mac.sessionTextInset(projectLeading: leading) == SidebarMetrics.sessionTextInset(projectLeading: leading))
            #expect(mac.childTextInset(projectLeading: leading) == SidebarMetrics.childTextInset(projectLeading: leading))
            #expect(mac.trunkX(projectLeading: leading) == SidebarMetrics.trunkX(projectLeading: leading))
            #expect(mac.childTrunkX(projectLeading: leading) == SidebarMetrics.childTrunkX(projectLeading: leading))
            #expect(mac.childElbowEnd(projectLeading: leading) == SidebarMetrics.childElbowEnd(projectLeading: leading))
        }
    }

    @Test func theTouchGeometryAtTheDefaultTextSize() {
        let touch = SidebarGeometry.touch(scale: 1)
        #expect(touch.tile == 28 && touch.tileCornerRadius == 8 && touch.glyph == 16)
        #expect(touch.projectLeading == 16 && touch.sessionTrailingPadding == 16 && touch.headerTrailingPadding == 16)
        #expect(touch.sessionMinHeight == 44 && touch.headerMinHeight == 52 && touch.toggleTarget == 44)
        #expect(touch.sessionLineHeight == nil && touch.tertiaryIdleRing)
        #expect(touch.nameInset(projectLeading: 16) == 54)
        #expect(touch.sessionTextInset(projectLeading: 16) == 82)
        #expect(touch.childTextInset(projectLeading: 16) == 110)
        #expect(touch.trunkX(projectLeading: 16) == 30)
        #expect(touch.childTrunkX(projectLeading: 16) == 58)
    }

    /// #977: touch has no hover, so its chevron trails the header whether collapsed or not; the Mac's stays on the tile
    /// while hovered or collapsed. Neither shows one for a project that can't collapse.
    @Test(arguments: [false, true], [false, true])
    func whereAProjectsCollapseChevronShows(hovering: Bool, collapsed: Bool) {
        let touch = SidebarGeometry.touch(scale: 1).collapsePlacement
        let mac = SidebarGeometry.mac.collapsePlacement
        #expect(touch.shown(canToggle: true, hovering: hovering, collapsed: collapsed) == .trailing)
        #expect(mac.shown(canToggle: true, hovering: hovering, collapsed: collapsed) == (hovering || collapsed ? .tile : nil))
        #expect(touch.shown(canToggle: false, hovering: hovering, collapsed: collapsed) == nil)
        #expect(mac.shown(canToggle: false, hovering: hovering, collapsed: collapsed) == nil)
    }

    /// Tile, glyph and columns follow the text up to 1.6x, never below the default; the tree stays on the tile's and the
    /// parent glyph's centres.
    @Test(arguments: [0.8, 1.0, 1.3, 1.6, 3.1])
    func theTouchGeometryScalesWithinItsLimits(scale: Double) {
        let touch = SidebarGeometry.touch(scale: scale)
        let applied = min(max(scale, 1), 1.6)
        #expect(abs(touch.tile - 28 * applied) < 0.01 && abs(touch.glyph - 16 * applied) < 0.01, "\(touch)")
        #expect(abs((touch.tileSymbolSize ?? 0) - 15 * applied) < 0.01)
        #expect(abs(touch.trunkX(projectLeading: 14) - (14 + touch.tile / 2)) < 0.01)
        let glyphLeft = 14 + touch.sessionGlyphIndent
        #expect(abs(touch.childTrunkX(projectLeading: 14) - (glyphLeft + touch.glyph / 2)) < 0.01)
        #expect(touch.elbowEnd(projectLeading: 14) > touch.trunkX(projectLeading: 14) + touch.elbowRadius)
        #expect(touch.childElbowEnd(projectLeading: 14) > touch.childTrunkX(projectLeading: 14) + touch.elbowRadius)
        #expect(touch.projectLeading == 16 && touch.sessionMinHeight == 44)
    }

    /// The row fills its minimum height with the title and glyph on its middle; bigger text grows it. The elbow is drawn
    /// on the title's middle either way, below it an approval part.
    @Test(arguments: [13.0, 40.0], [false, true])
    func aTouchRowsElbowFollowsItsTitle(fontSize: Double, approval: Bool) throws {
        let touch = SidebarGeometry.touch(scale: 1)
        let pending = approval ? PendingRequestSummary(requestID: "r", kind: .approval, tool: "Bash") : nil
        let row = SidebarSessionRowView(
            content: SidebarRowContent(name: "fix", glyph: .idle, pending: pending),
            leadingInset: touch.sessionTextInset(projectLeading: 14), tree: SidebarTreePosition(projectLeading: 14, isLast: false)
        )
        .font(.system(size: fontSize))
        let drawn = try draw(row, geometry: touch)
        let title = try #require(drawn.parts[.title]), glyph = try #require(drawn.parts[.glyph])
        #expect(drawn.size.height >= 44, "\(drawn.size)")
        if !approval {
            #expect(abs(title.midY - drawn.size.height / 2) < 1, "title \(title) in \(drawn.size)")
            if fontSize < 20 { #expect(abs(drawn.size.height - 44) < 0.5, "\(drawn.size)") }
        }
        #expect(abs(glyph.midY - title.midY) < 1 && glyph.width == 16, "glyph \(glyph) title \(title)")
        // The horizontal run of the elbow, between the trunk and the glyph.
        let inked = drawn.inkedRows(x: 36)
        #expect(!inked.isEmpty && inked.allSatisfy { abs($0 - title.midY) <= 1.5 }, "elbow at \(inked), title \(title)")
        // The trunk crosses the whole row.
        let trunk = drawn.inkedRows(x: touch.trunkX(projectLeading: 14))
        #expect(try #require(trunk.first) <= 1 && #require(trunk.last) >= drawn.size.height - 1.5, "\(trunk)")
    }

    /// A touch header is 52pt at least; its trunk runs from the tile's bottom to the row's.
    @Test func aTouchHeadersTrunkReachesTheRowsBottom() throws {
        let touch = SidebarGeometry.touch(scale: 1)
        let header = SidebarProjectHeaderView(
            projectName: "p", icon: .default, tint: nil, showsTrunk: true, selected: false, hovering: false,
            leadingPadding: 14, onNewSession: nil
        )
        let drawn = try draw(header, geometry: touch)
        let tile = try #require(drawn.parts[.tile]), name = try #require(drawn.parts[.title])
        #expect(abs(drawn.size.height - 52) < 0.5 && abs(tile.midY - 26) < 0.5, "\(drawn.size) tile \(tile)")
        #expect(tile.width == 28 && abs(tile.minX - 14) < 0.5 && abs(name.minX - 52) < 0.5, "tile \(tile) name \(name)")
        let below = drawn.inkedRows(x: 28).filter { $0 > tile.maxY + 0.5 }
        #expect(try #require(below.first) <= tile.maxY + 1.5 && #require(below.last) >= drawn.size.height - 1.5, "\(below)")
    }

    /// At 3x (an iPhone) the header's stub covers the same pixels as the row's trunk below it: no sideways step.
    @Test func theHeadersStubAndTheRowsTrunkCoverTheSamePixelsAt3x() throws {
        let touch = SidebarGeometry.touch(scale: 1)
        let tree = VStack(spacing: 0) {
            SidebarProjectHeaderView(
                projectName: "p", icon: .default, tint: nil, showsTrunk: true, selected: false, hovering: false,
                leadingPadding: 14, onNewSession: nil
            )
            SidebarSessionRowView(
                content: SidebarRowContent(name: "fix", glyph: .idle), leadingInset: touch.sessionTextInset(projectLeading: 14),
                tree: SidebarTreePosition(projectLeading: 14, isLast: false)
            )
            SidebarSessionRowView(
                content: SidebarRowContent(name: "next", glyph: .idle), leadingInset: touch.sessionTextInset(projectLeading: 14),
                tree: SidebarTreePosition(projectLeading: 14, isLast: true)
            )
        }
        let renderer = ImageRenderer(content: tree.environment(\.sidebarGeometry, touch).frame(width: 300))
        renderer.scale = 3
        let image = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        // The columns around the trunk (x = 28), half way down the stub and a little into the row.
        func profile(y: Double) -> [Int] {
            (78...90).map { Int(((image.colorAt(x: $0, y: Int(y * 3))?.alphaComponent ?? 0) * 20).rounded()) }
        }
        let stub = profile(y: 46), row = profile(y: 56)
        #expect(stub.contains { $0 > 0 } && stub == row, "stub \(stub), row \(row)")
        // Where the two rows meet (y = 52 + 44) the translucent line is no darker: no overlapping stroke ends.
        for y in [95.0, 95.5, 96, 96.5] {
            let joint = profile(y: y)
            #expect(joint == row, "at \(y): \(joint), row \(row)")
        }
    }

    /// The children disclosure is 44x44 and grows no row.
    @Test func theTouchDisclosureIs44PointsAndKeepsTheRowHeight() throws {
        let touch = SidebarGeometry.touch(scale: 1)
        let content = SidebarRowContent(name: "epic", glyph: .idle, childrenRollup: .init(count: 2, needYou: 0, worst: nil))
        let row = SidebarSessionRowView(
            content: content, leadingInset: touch.sessionTextInset(projectLeading: 14),
            tree: SidebarTreePosition(projectLeading: 14, isLast: true, nesting: .parent), toggleChildren: {}
        )
        let drawn = try draw(row, geometry: touch)
        let toggle = try #require(drawn.parts[.childrenToggle])
        #expect(abs(toggle.width - 44) < 0.5 && abs(toggle.height - 44) < 0.5, "\(toggle)")
        #expect(abs(drawn.size.height - 44) < 0.5, "\(drawn.size)")
        #expect(abs(toggle.maxX - (300 - 16)) < 0.5, "\(toggle)")
    }

    /// Collapsed, the children's count sits beside the chevron, not a whole touch target away; the target stays 44x44.
    @Test func theCollapsedRollupSitsBesideTheTouchChevron() throws {
        let touch = SidebarGeometry.touch(scale: 1)
        let content = SidebarRowContent(
            name: "epic", glyph: .idle, childrenRollup: .init(count: 2, needYou: 0, worst: nil), childrenCollapsed: true
        )
        let row = SidebarSessionRowView(
            content: content, leadingInset: touch.sessionTextInset(projectLeading: 14),
            tree: SidebarTreePosition(projectLeading: 14, isLast: true, nesting: .parent), toggleChildren: {}
        )
        let drawn = try draw(row, geometry: touch)
        let scale = Double(drawn.image.pixelsWide) / drawn.size.width
        // The trailing half holds only the count and the chevron.
        let inked = (drawn.image.pixelsWide / 2..<drawn.image.pixelsWide).filter { x in
            (0..<drawn.image.pixelsHigh).contains { (drawn.image.colorAt(x: x, y: $0)?.alphaComponent ?? 0) > 0.05 }
        }.map { Double($0) / scale }
        let gaps = zip(inked, inked.dropFirst()).map { $1 - $0 }
        #expect(!gaps.isEmpty && gaps.allSatisfy { $0 <= 16 }, "inked columns \(inked)")
        let toggle = try #require(drawn.parts[.childrenToggle])
        #expect(abs(toggle.width - 44) < 0.5 && abs(toggle.height - 44) < 0.5, "\(toggle)")
        #expect(abs(toggle.maxX - (300 - 16)) < 0.5 && abs(drawn.size.height - 44) < 0.5, "\(toggle) \(drawn.size)")
    }

    /// #977: a touch project header's chevron is a trailing 44x44 target in a row of the same height, the collapsed
    /// count beside it; without a toggle there is none.
    @Test(arguments: [false, true])
    func theTouchProjectChevronTrailsTheHeader(collapsed: Bool) throws {
        func header(toggle: (() -> Void)?) -> SidebarProjectHeaderView {
            SidebarProjectHeaderView(
                projectName: "p", icon: .default, tint: nil, rollup: .init(count: 3, needYou: 0, worst: nil),
                collapsed: collapsed, selected: false, hovering: false, leadingPadding: 16, onNewSession: nil,
                onToggleCollapse: toggle
            )
        }
        let touch = SidebarGeometry.touch(scale: 1)
        let drawn = try draw(header(toggle: {}), geometry: touch)
        let chevron = try #require(drawn.parts[.collapse])
        #expect(abs(chevron.width - 44) < 0.5 && abs(chevron.height - 44) < 0.5, "\(chevron)")
        #expect(abs(chevron.maxX - (300 - 16)) < 0.5, "\(chevron)")
        #expect(abs(drawn.size.height - 52) < 0.5, "\(drawn.size)")
        #expect(try draw(header(toggle: nil), geometry: touch).parts[.collapse] == nil)
    }

    /// The idle ring in a touch row is darker than the tree lines'; the Mac's is as faint as they are.
    @Test func theTouchIdleRingIsDarkerThanTheMacs() throws {
        func ink(_ geometry: SidebarGeometry) throws -> Double {
            let drawn = try draw(StatusGlyph(.idle, kind: .root), geometry: geometry, width: geometry.glyph)
            let image = drawn.image
            return (0..<image.pixelsWide).flatMap { x in (0..<image.pixelsHigh).map { image.colorAt(x: x, y: $0)?.alphaComponent ?? 0 } }
                .max() ?? 0
        }
        #expect(try ink(.touch(scale: 1)) > 0)
        #expect(try ink(.touch(scale: 1)) != ink(.mac))
    }

    /// An image tile takes the geometry's size too.
    @Test func anImageTileTakesTheTouchTileSize() throws {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        let image = ProjectTileImage(project: ProjectID(host: HostID(rawValue: "h"), local: "touch-tile"), data: png)
        let header = SidebarProjectHeaderView(
            projectName: "p", icon: .image("t"), iconImage: image, tint: nil, selected: false, hovering: false,
            onNewSession: nil
        )
        let tile = try #require(try draw(header, geometry: .touch(scale: 1)).parts[.tile])
        #expect(tile.width == 28 && tile.height == 28, "\(tile)")
    }

    /// The selection wash is inset by the geometry's side inset.
    @Test(arguments: [SidebarGeometry.mac, .touch(scale: 1)])
    func theSelectionWashIsInsetFromTheRowsSides(geometry: SidebarGeometry) throws {
        let drawn = try draw(SidebarSelectionBackground(selected: true).frame(height: 40), geometry: geometry)
        let columns = (0..<drawn.image.pixelsWide).filter {
            (drawn.image.colorAt(x: $0, y: drawn.image.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.05
        }
        let scale = Double(drawn.image.pixelsWide) / drawn.size.width
        #expect(abs(Double(try #require(columns.first)) / scale - geometry.selectionInset) <= 1)
        #expect(abs(drawn.size.width - Double(try #require(columns.last) + 1) / scale - geometry.selectionInset) <= 1)
    }

    // MARK: Harness

    private struct Drawn {
        let size: CGSize
        let parts: [SidebarLayoutPart: CGRect]
        let image: NSBitmapImageRep

        /// The y (points, from the top) of every pixel row with ink at `x`.
        func inkedRows(x: Double) -> [Double] {
            let scale = Double(image.pixelsWide) / size.width
            // A 1pt line centred on `x` covers the pixels either side of it.
            let columns = [Int((x * scale).rounded(.down)) - 1, Int((x * scale).rounded(.down))]
            return (0..<image.pixelsHigh).filter { y in columns.contains { (image.colorAt(x: $0, y: y)?.alphaComponent ?? 0) > 0.05 } }
                .map { (Double($0) + 0.5) / scale }
        }
    }

    private func draw<V: View>(_ view: V, geometry: SidebarGeometry, width: Double = 300) throws -> Drawn {
        let box = GeometryFramesBox()
        let root = view
            .environment(\.sidebarGeometry, geometry)
            .frame(width: width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .overlayPreferenceValue(SidebarLayoutAnchors.self) { anchors in
                GeometryReader { proxy in
                    Color.clear.preference(key: GeometryFramesKey.self, value: anchors.mapValues { proxy[$0] })
                }
            }
            .onPreferenceChange(GeometryFramesKey.self) { box.frames = $0 }
        let host = NSHostingView(rootView: root)
        let size = host.fittingSize
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return Drawn(size: size, parts: box.frames ?? [:], image: image)
    }
}

@MainActor private final class GeometryFramesBox { var frames: [SidebarLayoutPart: CGRect]? }

private struct GeometryFramesKey: PreferenceKey {
    static let defaultValue: [SidebarLayoutPart: CGRect]? = nil
    static func reduce(value: inout [SidebarLayoutPart: CGRect]?, nextValue: () -> [SidebarLayoutPart: CGRect]?) {
        value = value ?? nextValue()
    }
}
#endif
