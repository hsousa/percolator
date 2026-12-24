import Foundation
import PercolatorClient
import SwiftUI
import Testing
@testable import PercolatorUI
#if os(macOS)
import AppKit
#endif

@Suite(.timeLimit(.minutes(1))) struct ProgramIconTests {
    private func logoID(_ names: [String]?) -> String? {
        guard case .logo(let logo)? = ProgramIcon.resolve(names) else { return nil }
        return logo.id
    }

    // MARK: Resolution

    @Test func theFirstNameWithAnIconWins() {
        #expect(logoID(["nvim"]) == "nvim")
        #expect(logoID(["vite", "npx"]) == "vite")
        #expect(logoID(["deploy.sh", "bash"]) == "bash", "a script without an icon falls back to what runs it")
        #expect(logoID(["lazygit"]) == "git", "programs can share a logo")
    }

    @Test func anAgentCLIUsesItsProvidersMark() {
        for name in ProviderAssets.names {
            guard case .agent(let icon)? = ProgramIcon.resolve([name, "node"]) else {
                Issue.record("\(name) has no provider mark")
                continue
            }
            #expect(ProviderMark.drawing(for: icon) == .asset(name))
        }
    }

    @Test func aProgramWithoutALogoGetsASymbol() {
        #expect(ProgramIcon.resolve(["make"]) == .symbol("hammer.fill"))
    }

    @Test func nothingKnownKeepsTheTerminalGlyph() {
        #expect(ProgramIcon.resolve(nil) == nil)
        #expect(ProgramIcon.resolve([]) == nil)
        #expect(ProgramIcon.resolve(["my-tool", "zsh"]) == nil)
        #expect(ProgramIcon.resolve(["", "symbol", "nvim|"]) == nil)
    }

    // MARK: Generated table

    @Test func everyTableLineIsAnIconAndNoProgramRepeats() {
        let lines = ProgramIconData.table.split(separator: "\n")
        #expect(lines.count > 80)
        var seen: Set<String> = []
        for line in lines {
            let entry = ProgramIconTable.entry(line)
            #expect(entry != nil, "malformed: \(line.prefix(60))")
            for program in entry?.programs ?? [] {
                #expect(seen.insert(program).inserted, "\(program) is listed twice")
                #expect(!ProviderAssets.contains(program), "\(program) has a provider mark")
            }
        }
        #expect(ProgramIconTable.icons.count == seen.count)
    }

    @Test func everyLogoHasAPathInsideItsBoxAndEverySymbolExists() {
        for (program, icon) in ProgramIconTable.icons {
            switch icon {
            case .logo(let logo):
                let path = ProgramLogoPath.parse(logo.path)
                #expect(path != nil, "\(program): bad path")
                let bounds = path?.boundingRect ?? .zero
                #expect(bounds.width > 4 || bounds.height > 4, "\(program): empty path")
                #expect(CGRect(x: -0.1, y: -0.1, width: 24.2, height: 24.2).contains(bounds), "\(program): \(bounds)")
            case .symbol(let name):
                #if os(macOS)
                #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(program): no symbol \(name)")
                #endif
            case .agent:
                Issue.record("\(program): the table has no provider marks")
            }
        }
    }

    @Test(arguments: [
        "", "nvim", "nvim|57A143", "|57A143|M 0 0 Z", "nvim|57A14|M 0 0 Z", "nvim|GGGGGG|M 0 0 Z", "nvim|+7A143|M 0 0 Z", "nvim|57A143|", "make|symbol|",
    ])
    func aMalformedTableLineIsNoIcon(_ line: String) {
        #expect(ProgramIconTable.entry(Substring(line)) == nil)
    }

    // MARK: Paths

    @Test func aPathReadsItsCommands() {
        var expected = Path()
        expected.move(to: CGPoint(x: 1, y: 2))
        expected.addLine(to: CGPoint(x: 3.5, y: 4))
        expected.addCurve(to: CGPoint(x: 9, y: 10), control1: CGPoint(x: 5, y: 6), control2: CGPoint(x: 7, y: 8))
        expected.closeSubpath()
        #expect(ProgramLogoPath.parse("M 1 2 L 3.5 4 C 5 6 7 8 9 10 Z") == expected)
    }

    @Test(arguments: ["", "L 1 2", "M 1", "M 1 x", "M 1 2 A 1 2", "M 1 2 C 1 2 3 4", "1 2", "M 1 2 L nan 3"])
    func aMalformedPathIsRefused(_ data: String) {
        #expect(ProgramLogoPath.parse(data) == nil)
    }

    // MARK: Colours

    @Test func theGlyphContrastsWithItsTile() {
        #expect(ProgramTile.glyphIsLight(on: 0x000000))
        #expect(ProgramTile.glyphIsLight(on: 0x3776AB))
        #expect(!ProgramTile.glyphIsLight(on: 0xF7DF1E))
        #expect(!ProgramTile.glyphIsLight(on: 0xFFFFFF))
    }

    @Test func onlyATileThatCouldVanishGetsAnEdge() {
        #expect(ProgramTile.needsEdge(0x000000))
        #expect(ProgramTile.needsEdge(0xFFFFFF))
        #expect(!ProgramTile.needsEdge(0x3776AB))
    }

    #if os(macOS)
    /// Tile colour at the left edge's middle, and the glyph's colour somewhere inside. `just` is black, so has an edge.
    @MainActor @Test(arguments: [("nvim", 0x57A143, 1.0), ("make", 0x6E6E73, 1), ("just", 0x000000, 1), ("brew", 0xFBB040, 0)])
    func aTileDrawsItsColourAndItsGlyph(program: String, rgb: Int, glyph: Double) throws {
        let icon = try #require(ProgramIcon.resolve([program]))
        let pixel = try pixels(of: icon)
        func isClose(_ pixel: [Double], _ colour: [Double]) -> Bool {
            zip(pixel, colour).allSatisfy { abs($0 - $1) < 0.05 }
        }
        let tile = [16, 8, 0].map { Double(rgb >> $0 & 0xFF) / 255 } + [1]
        #expect(isClose(pixel(4, 32), tile), "\(program): \(pixel(4, 32))")
        let hasGlyph = (12..<52).contains { x in (12..<52).contains { isClose(pixel(x, $0), [glyph, glyph, glyph, 1]) } }
        #expect(hasGlyph, "\(program): no glyph")
    }

    @MainActor @Test func anAgentsMarkDrawsWithoutATile() throws {
        let icon = try #require(ProgramIcon.resolve(["claude"]))
        #expect(try pixels(of: icon)(1, 1)[3] == 0)
    }

    /// `icon` drawn 64 points square, read as sRGB components with alpha (`colorAt` answers in another colour space).
    @MainActor private func pixels(of icon: ProgramIcon) throws -> (Int, Int) -> [Double] {
        try pixels(of: #require(ImageRenderer(content: ProgramIconView(icon: icon, size: 64)).cgImage))
    }

    /// The menu's image (#1394): at the screen's scale, and a mark without a colour of its own drawn for the appearance.
    @MainActor @Test func theMenuImageFollowsTheScaleAndTheAppearance() throws {
        let codex = try #require(ProgramIcon.resolve(["codex"]))
        for (scheme, expected) in [(ColorScheme.light, 0.0), (.dark, 1.0)] {
            let pixel = try pixels(of: #require(ProgramIconImage.render(codex, size: 32, colorScheme: scheme, scale: 2)))
            let opaque = (0..<64).flatMap { x in (0..<64).map { pixel(x, $0) } }.filter { $0[3] > 0.8 }
            #expect(!opaque.isEmpty)
            #expect(opaque.allSatisfy { abs($0[0] / $0[3] - expected) < 0.2 }, "\(scheme)")
        }
        let nvim = try #require(ProgramIcon.resolve(["nvim"]))
        let tile = try pixels(of: #require(ProgramIconImage.render(nvim, size: 32, colorScheme: .dark, scale: 2)))(4, 32)
        #expect(tile[1] > tile[0] && tile[1] > tile[2] && tile[3] > 0.95, "nvim keeps its green: \(tile)")
        // The view a menu row takes draws that image, at the size asked for.
        let row = try #require(ImageRenderer(content: ProgramIconImage(icon: nvim, size: 64).environment(\.displayScale, 1)).cgImage)
        let drawn = try pixels(of: row)(4, 32)
        #expect(drawn[1] > drawn[0] && drawn[1] > drawn[2] && drawn[3] > 0.95, "\(drawn)")
    }

    @MainActor private func pixels(of image: CGImage) throws -> (Int, Int) -> [Double] {
        #expect(image.width == 64 && image.height == 64)
        var bytes = [UInt8](repeating: 0, count: 64 * 64 * 4)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        try bytes.withUnsafeMutableBytes { buffer in
            let context = try #require(CGContext(
                data: buffer.baseAddress, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 64 * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        return { [bytes] x, y in (0..<4).map { Double(bytes[(y * 64 + x) * 4 + $0]) / 255 } }
    }
    #endif
}
