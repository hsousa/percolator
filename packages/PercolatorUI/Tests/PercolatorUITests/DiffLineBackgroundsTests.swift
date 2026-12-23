#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
@testable import PercolatorUI

/// The unwrapped diff's bands follow the text's exact line height, not the height they get: an always-shown horizontal
/// scroll bar under the code makes that taller (#1430).
@MainActor @Suite(.timeLimit(.minutes(1))) struct DiffLineBackgroundsTests {
    @Test func aScrollBarUnderTheCodeMovesNoBand() throws {
        let bands = DiffLineBackgrounds(kinds: [.line(.context), .line(.added), .line(.context)], lineHeight: 10)
        let renderer = ImageRenderer(content: bands.frame(width: 20, height: 45))
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        let filled = (0..<bitmap.pixelsHigh).filter { (bitmap.colorAt(x: 10, y: $0)?.alphaComponent ?? 0) > 0 }
        #expect(filled == Array(10..<20))
    }
}
#endif
