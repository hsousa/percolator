import AppKit
import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

/// The drawn cell's colours are SwiftUI's (#813): `.style.opacity(x)` multiplies the style's own alpha (the label colours
/// are translucent), so the drawn twin must too; a raw JSON tile's text reads at >= 4.5:1 on its fill in both appearances.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptDrawnColourTests {
    nonisolated static let appearances: [NSAppearance.Name] = [.aqua, .darkAqua]

    typealias Components = (red: Double, green: Double, blue: Double, alpha: Double)

    static func resolved(_ color: NSColor, in name: NSAppearance.Name) throws -> Components {
        var srgb: NSColor?
        try #require(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
            srgb = NSColor(cgColor: color.cgColor)?.usingColorSpace(.sRGB)
        }
        let value = try #require(srgb)
        return (value.redComponent, value.greenComponent, value.blueComponent, value.alphaComponent)
    }

    /// `top` source-over an opaque `bottom`.
    static func over(_ top: Components, _ bottom: Components) -> Components {
        let alpha = top.alpha
        return (top.red * alpha + bottom.red * (1 - alpha), top.green * alpha + bottom.green * (1 - alpha),
                top.blue * alpha + bottom.blue * (1 - alpha), 1)
    }

    static func rgb(_ value: Components) -> RGB {
        func byte(_ component: Double) -> UInt32 { UInt32((min(max(component, 0), 1) * 255).rounded()) }
        return RGB(byte(value.red) << 16 | byte(value.green) << 8 | byte(value.blue))
    }

    static func noticeLayout() -> RowLayout {
        let row = TranscriptRow.notice(id: "notice", .object(["type": .string("mystery")]))
        let context = TranscriptLayoutContext(width: 700, bodySize: TranscriptType.defaultBodySize, linkingFiles: false)
        return TranscriptLayoutBuilder.layout(row, version: 1, context: context, pieces: TranscriptPieceCache())
    }

    /// Each drawn twin of a SwiftUI `.opacity(x)` colour has the base colour's alpha times `x`, per appearance.
    @Test(arguments: appearances) func opacityScalesTheBaseColoursAlpha(_ name: NSAppearance.Name) throws {
        let pairs: [(drawn: NSColor, base: NSColor, factor: Double)] = [
            (TranscriptDrawnCell.color(.quaternaryHalf), .quaternaryLabelColor, 0.5),
            (TranscriptDrawnCell.quoteBarColor, .secondaryLabelColor, 0.5),
            (TranscriptDrawnCell.chipColor, .labelColor, ChipRects.opacity),
            (TranscriptDrawnCell.tokenColor, .labelColor, PromptTokenRuns.chipBackgroundOpacity),
        ]
        for (index, pair) in pairs.enumerated() {
            let drawn = try Self.resolved(pair.drawn, in: name), base = try Self.resolved(pair.base, in: name)
            #expect(abs(drawn.alpha - base.alpha * pair.factor) < 0.002, "colour \(index) in \(name.rawValue): \(drawn.alpha)")
            #expect(drawn.red == base.red && drawn.green == base.green && drawn.blue == base.blue)
        }
    }

    /// The drawn Unrecognized output tile is a content block (#1443): it paints the code fill.
    @Test(arguments: appearances) func theDrawnNoticeTilePaintsTheCodeFill(_ name: NSAppearance.Name) throws {
        let layout = Self.noticeLayout()
        let cell = TranscriptDrawnCell(frame: NSRect(x: 0, y: 0, width: 760, height: layout.height))
        cell.appearance = NSAppearance(named: name)
        cell.show(layout)
        let rep = try #require(cell.bitmapImageRepForCachingDisplay(in: cell.bounds))
        cell.cacheDisplay(in: cell.bounds, to: rep)
        let scale = Double(rep.pixelsWide) / 760
        let backdrop = try #require(layout.backdrops.first)
        // The tile's right end, clear of the text.
        let x = TranscriptDrawnCell.contentX(width: 760) + backdrop.rect.maxX - 4
        let pixel = try #require(rep.colorAt(x: Int(x * scale), y: Int(backdrop.rect.midY * scale)))
        let expected = try Self.resolved(TranscriptDrawnCell.color(PieceLayout.FillStyle.code), in: name)
        let drawn = try #require(pixel.usingColorSpace(.sRGB))
        #expect(abs(drawn.alphaComponent - expected.alpha) < 2.0 / 255, "fill alpha \(drawn.alphaComponent) in \(name.rawValue)")
        for (got, want) in [(drawn.redComponent, expected.red), (drawn.greenComponent, expected.green),
                            (drawn.blueComponent, expected.blue)] {
            #expect(abs(got - want) < 3.0 / 255, "fill \(drawn) in \(name.rawValue)")
        }
    }

    /// Every text role in the tile (caption and JSON) meets 4.5:1 against the fill over the window background.
    @Test(arguments: appearances) func theNoticeTilesTextMeetsContrast(_ name: NSAppearance.Name) throws {
        let layout = Self.noticeLayout()
        let roles = Set(layout.pieces.flatMap { $0.layout.texts.flatMap { $0.layout.lines.flatMap { $0.runs.map(\.role) } } })
        try #require(!roles.isEmpty)
        let window = try Self.resolved(.windowBackgroundColor, in: name)
        let fill = Self.over(try Self.resolved(TranscriptDrawnCell.color(PieceLayout.FillStyle.code), in: name), window)
        for role in roles {
            let text = Self.over(try Self.resolved(TranscriptDrawnCell.color(role), in: name), fill)
            let ratio = RGB.contrast(Self.rgb(text), Self.rgb(fill))
            #expect(ratio >= 4.5, "\(role) at \(ratio):1 in \(name.rawValue)")
        }
    }
}
