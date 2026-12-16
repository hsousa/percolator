#if os(macOS)
import AppKit
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

/// #1443: hosted content blocks (`transcriptContentBlock()`) paint what the drawn `ContentBlockFrame` does: the code fill
/// inside, corners cut to the block radius.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct TranscriptContentBlockTests {
    nonisolated static let styles: [TranscriptStyle] = [.mac, ContentBlockFrameLayoutTests.odd]

    /// `view` drawn in light mode at its fitting size: the bitmap and its size in points.
    static func render(_ view: some View, style: TranscriptStyle) throws -> (NSBitmapImageRep, CGSize) {
        let host = NSHostingView(rootView: view.environment(\.transcriptStyle, style).fixedSize())
        host.appearance = NSAppearance(named: .aqua)
        host.frame = CGRect(origin: .zero, size: host.fittingSize)
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        return (rep, host.bounds.size)
    }

    static func pixel(_ rep: NSBitmapImageRep, size: CGSize, x: Double, y: Double) throws -> NSColor {
        let scale = Double(rep.pixelsWide) / size.width
        return try #require(rep.colorAt(x: Int(x * scale), y: Int(y * scale))?.usingColorSpace(.sRGB))
    }

    /// The code fill at (`x`, `y`) and a clear top-left corner.
    static func expectBlock(_ rep: NSBitmapImageRep, size: CGSize, x: Double, y: Double, corner: Bool = true) throws {
        var expected: NSColor?
        try #require(NSAppearance(named: .aqua)).performAsCurrentDrawingAppearance {
            expected = NSColor(cgColor: TranscriptDrawnCell.color(PieceLayout.FillStyle.code).cgColor)?.usingColorSpace(.sRGB)
        }
        let want = try #require(expected)
        let got = try pixel(rep, size: size, x: x, y: y)
        for (a, b) in [(got.redComponent, want.redComponent), (got.greenComponent, want.greenComponent),
                       (got.blueComponent, want.blueComponent), (got.alphaComponent, want.alphaComponent)] {
            #expect(abs(a - b) < 3.0 / 255, "\(got) vs \(want)")
        }
        if corner { #expect(try pixel(rep, size: size, x: 0, y: 0).alphaComponent < 0.05, "rounded corner") }
    }

    @Test(arguments: styles) func rawJSONIsABlock(style: TranscriptStyle) throws {
        let (rep, size) = try Self.render(RawJSONTile(value: .object(["k": .string("v")])).frame(width: 300), style: style)
        try Self.expectBlock(rep, size: size, x: size.width - 4, y: size.height / 2)
    }

    @Test(arguments: styles) func aTableIsABlock(style: TranscriptStyle) throws {
        let blocks = AgentMarkdown.parse("| a | b |\n|---|---|\n| 1 | 2 |", imageScheme: nil)
        let model = try #require(blocks.lazy.compactMap { if case .table(let model) = $0 { model } else { nil } }.first)
        let (rep, size) = try Self.render(MarkdownTableView(table: model), style: style)
        try Self.expectBlock(rep, size: size, x: size.width - 4, y: size.height / 2)
    }

    /// A generating image's placeholder: a block `maxContentHeight` square under the header line.
    @Test(arguments: styles) func theImagePlaceholderIsABlock(style: TranscriptStyle) throws {
        let tool = ToolRow(id: "t", name: "imageGeneration", input: .object([:]), result: nil, children: [])
        let (rep, size) = try Self.render(ToolLine(tool: tool).frame(width: 400), style: style)
        let side = ToolBodyMetrics.maxContentHeight
        #expect(size.height >= side)
        try Self.expectBlock(rep, size: size, x: side - 6, y: size.height - side / 2, corner: false)
    }
}
#endif
