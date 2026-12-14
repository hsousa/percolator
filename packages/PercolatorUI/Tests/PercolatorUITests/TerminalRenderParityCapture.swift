#if os(macOS)
import AppKit
import Foundation
import Metal
@testable import SwiftTerm
import Testing
@testable import PercolatorUI

/// The same `SwiftTermRenderer` state drawn by both renderers (#572): CoreGraphics through SwiftTerm's own draw into a
/// bitmap, Metal through its snapshot render into a readable texture (`capturesRenderedTexture`, as its
/// `compareMetalSurfaces` does). Writes one PNG per scene (CoreGraphics on top, Metal below) for a person or agent to
/// look at. No pixel score: antialiasing and emoji scaling differ by design, and the CoreGraphics copy sits a few points
/// higher (capture offset), so only a look tells a real difference.
/// Opt-in: `PERCOLATOR_RENDER_PARITY_OUT=<dir> scripts/test.sh PercolatorUI --filter TerminalRenderParityCapture`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["PERCOLATOR_RENDER_PARITY_OUT"] != nil), .timeLimit(.minutes(5)))
struct TerminalRenderParityCapture {
    static let directory = URL(fileURLWithPath: ProcessInfo.processInfo.environment["PERCOLATOR_RENDER_PARITY_OUT"] ?? "/tmp")

    struct Scene {
        let name: String
        let bytes: String
        var prepare: @MainActor (SwiftTermRenderer) -> Void = { _ in }
    }

    static let attributes = """
        \u{1B}[0mplain \u{1B}[1mbold\u{1B}[0m \u{1B}[3mitalic\u{1B}[0m \u{1B}[1;3mbold-italic\u{1B}[0m \u{1B}[2mdim\u{1B}[0m \
        \u{1B}[4munderline\u{1B}[0m \u{1B}[4:3mcurly\u{1B}[0m \u{1B}[21mdouble\u{1B}[0m \u{1B}[9mstrike\u{1B}[0m \u{1B}[7minverse\u{1B}[0m\r
        \u{1B}[30m30\u{1B}[31m31\u{1B}[32m32\u{1B}[33m33\u{1B}[34m34\u{1B}[35m35\u{1B}[36m36\u{1B}[37m37 \
        \u{1B}[90m90\u{1B}[91m91\u{1B}[92m92\u{1B}[93m93\u{1B}[94m94\u{1B}[95m95\u{1B}[96m96\u{1B}[97m97\u{1B}[0m\r
        \u{1B}[41m 41 \u{1B}[42m 42 \u{1B}[43m 43 \u{1B}[44m 44 \u{1B}[45m 45 \u{1B}[46m 46 \u{1B}[0m \
        \u{1B}[38;5;208m256-208\u{1B}[0m \u{1B}[48;5;24m bg 24 \u{1B}[0m \u{1B}[38;2;255;105;180mtruecolor\u{1B}[0m \
        \u{1B}[48;2;30;60;90;38;2;250;250;210m true bg \u{1B}[0m\r
        \(String((0 ..< 72).map { index in "\u{1B}[48;2;\(index * 3);\(120 - index);\(255 - index * 3)m " }.joined()))\u{1B}[0m\r
        \u{1B}]8;;https://example.com\u{1B}\\hyperlink\u{1B}]8;;\u{1B}\\ then text\r
        """

    static let glyphs = """
        box ┌──┬──┐ ╔══╦══╗ ╭──╮ ━┃┏┓┗┛ ▏▎▍▌▋▊▉█ ░▒▓ ▀▄ ⣿⡇ ◢◣◤◥\r
            │  │  │ ║  ║  ║ │  │\r
            ├──┼──┤ ╠══╬══╣ ╰──╯\r
            └──┴──┘ ╚══╩══╝\r
        \u{1B}[44;37m powerline \u{1B}[34;42m\u{E0B0}\u{1B}[30m branch \u{E0A0} main \u{1B}[32;49m\u{E0B0}\u{1B}[0m \u{E0B2}\u{E0B1}\u{E0B3}\r
        nerd \u{F121} \u{F07B} \u{E718} \u{F418} \u{F0E7} \u{E7A8} \u{F31B} \u{F17A}\r
        wide 終端レンダラー 测试 한국어 |end\r
        emoji 🚀✅❌🔥📦 👍🏽 🇵🇹 👨‍👩‍👧 |end\r
        combining é ä ñ a\u{301}\u{302} q\u{323}\u{307} |end\r
        """

    static let tui = """
        \u{1B}[?1049h\u{1B}[H\u{1B}[2J\u{1B}[1;1H\u{1B}[30;46m  htop-like header \(String(repeating: " ", count: 60))\u{1B}[0m\r
        \u{1B}[2;1H  CPU[\u{1B}[32m||||||||\u{1B}[31m|||\u{1B}[0m          42.0%]\r
        \u{1B}[3;1H  Mem[\u{1B}[32m|||||||||||||\u{1B}[0m     6.1G/32.0G]\r
        \u{1B}[5;1H\u{1B}[7m  PID USER      CPU%  COMMAND                     \u{1B}[0m\r
        \u{1B}[6;1H 1234 hsousa    12.5  percolatord\r
        \u{1B}[7;1H\u{1B}[30;42m 2345 hsousa     3.2  swift-frontend              \u{1B}[0m\r
        \u{1B}[2 q
        """

    static let scenes: [Scene] = [
        Scene(name: "attributes", bytes: attributes),
        Scene(name: "glyphs", bytes: glyphs),
        Scene(name: "selection", bytes: attributes) { view in
            view.selection.setSelection(start: Position(col: 6, row: 0), end: Position(col: 30, row: 2))
        },
        Scene(name: "theme-light", bytes: attributes) { view in
            view.apply(theme: .system(.light, increasedContrast: false))
        },
        Scene(name: "theme-dark", bytes: attributes) { view in
            view.apply(theme: .system(.dark, increasedContrast: false))
        },
        Scene(name: "cursor-bar", bytes: "$ echo hi\u{1B}[6 q"),
        Scene(name: "cursor-underline", bytes: "$ echo hi\u{1B}[4 q"),
        Scene(name: "tui", bytes: tui),
    ]

    /// A 90x14 pane in a hidden window at the main screen's backing scale. A test process's window never becomes key, so
    /// the caret ignores focus (unfocused draws a hollow block whatever the style).
    func makeView() -> (TestWindow, SwiftTermRenderer) {
        let view = SwiftTermRenderer(frame: CGRect(x: 0, y: 0, width: 900, height: 300))
        // The live view stays on CoreGraphics (its caret view draws into the top copy); Metal renders its own copy.
        view.enableMetal = { _ in }
        view.resize(cols: 90, rows: 14)
        let size = view.getOptimalFrameSize().size
        let window = TestWindow(size: size, styleMask: [.borderless])
        view.frame = CGRect(origin: .zero, size: size)
        window.contentView = view
        window.showOnScreenHidden()
        view.caretViewTracksFocus = false
        return (window, view)
    }

    /// The view's layer tree rendered into a bitmap at `scale` (`cacheDisplay` misses SwiftTerm's drawing); under
    /// CoreGraphics the cursor is a separate view, so its sublayer comes along.
    func coreGraphicsPixels(_ view: SwiftTermRenderer, scale: CGFloat) throws -> NSBitmapImageRep {
        let width = Int(view.bounds.width * scale), height = Int(view.bounds.height * scale)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let cg = context.cgContext
        // In the app the view's layer paints the default background under SwiftTerm's draw.
        cg.setFillColor(view.nativeBackgroundColor.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        cg.scaleBy(x: scale, y: scale)
        // SwiftTerm's CoreGraphics draw paints only the rows its snapshot marks dirty: mark them all, take a fresh
        // snapshot, then draw into this context.
        view.invalidateTerminalContents()
        _ = view.refreshSnapshotForMetal()
        if view.isFlipped {
            cg.translateBy(x: 0, y: view.bounds.height)
            cg.scaleBy(x: 1, y: -1)
        }
        view.drawTerminalContents(dirtyRect: view.bounds, context: cg, bufferOffset: 0)
        if let caret = view.caretView, caret.superview === view, !caret.isHidden, let layer = caret.layer {
            cg.saveGState()
            cg.translateBy(x: caret.frame.minX, y: caret.frame.minY)
            layer.render(in: cg)
            cg.restoreGState()
        }
        context.flushGraphics()
        return rep
    }

    func metalPixels(_ view: SwiftTermRenderer, scale: CGFloat) throws -> NSBitmapImageRep {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let target = TerminalMetalLayerView(frame: view.bounds)
        target.renderDevice = device
        target.metalLayer.framebufferOnly = false
        target.renderContentsScale = scale
        target.renderDrawableSize = CGSize(width: view.bounds.width * scale, height: view.bounds.height * scale)
        let renderer = try MetalTerminalRenderer(target: target)
        renderer.waitForCompletionAfterCommit = true
        renderer.capturesRenderedTexture = true
        #expect(view.renderSnapshotForMetal(renderer: renderer, target: target))
        let texture = try #require(renderer.lastRenderedTexture)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: texture.width, pixelsHigh: texture.height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: texture.width * 4, bitsPerPixel: 32))
        let data = try #require(rep.bitmapData)
        texture.getBytes(data, bytesPerRow: texture.width * 4, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
        // BGRA -> RGBA.
        for index in stride(from: 0, to: texture.width * texture.height * 4, by: 4) { swap(&data[index], &data[index + 2]) }
        return rep
    }

    /// CoreGraphics above Metal, one PNG.
    func write(_ top: NSBitmapImageRep, _ bottom: NSBitmapImageRep, name: String) throws {
        let width = max(top.pixelsWide, bottom.pixelsWide), gap = 8
        let height = top.pixelsHigh + gap + bottom.pixelsHigh
        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            NSColor.magenta.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            top.draw(in: NSRect(x: 0, y: bottom.pixelsHigh + gap, width: top.pixelsWide, height: top.pixelsHigh))
            bottom.draw(in: NSRect(x: 0, y: 0, width: bottom.pixelsWide, height: bottom.pixelsHigh))
            return true
        }
        let tiff = try #require(image.tiffRepresentation)
        let rep = try #require(NSBitmapImageRep(data: tiff))
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: Self.directory.appending(path: "\(name).png"))
    }

    @Test func scenesThroughBothRenderers() async throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        for scene in Self.scenes {
            let (window, view) = makeView()
            defer { window.close() }
            view.feed(Data(scene.bytes.utf8))
            await view.drained()
            // A live font change on every scene: it exercises `setFontKeepingTerminalState` under both renderers and
            // forces the full CoreGraphics redraw the capture needs (it paints only dirty rows otherwise). Before the
            // scene's own step: a font change clears the selection.
            view.apply(fontFamily: "Menlo", size: 14)
            scene.prepare(view)
            await view.drained()
            await runMainLoop(for: 0.3)
            let coreGraphics = try coreGraphicsPixels(view, scale: window.backingScaleFactor)
            let metal = try metalPixels(view, scale: window.backingScaleFactor)
            #expect(coreGraphics.pixelsWide == metal.pixelsWide && coreGraphics.pixelsHigh == metal.pixelsHigh)
            try write(coreGraphics, metal, name: scene.name)
        }
        print("TerminalRenderParityCapture: \(Self.scenes.count) scenes in \(Self.directory.path)")
    }
}
#endif
