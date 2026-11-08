import SwiftUI
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct RawJSONTests {
    @Test func prettyPrintsSortedKeysAcrossLines() {
        let text = JSONValue.object(["b": .number(1), "a": .string("x/y")]).prettyPrinted
        #expect(text.contains("\n"))
        #expect(text.firstRange(of: "\"a\"")!.lowerBound < text.firstRange(of: "\"b\"")!.lowerBound)
        #expect(text.contains("x/y"))
    }

    @Test func diffGutterNeverRelaysOnColourAlone() {
        #expect(InlineDiffView.gutter(.added) == "+")
        #expect(InlineDiffView.gutter(.removed) == "−")
    }
}

@Suite(.timeLimit(.minutes(1))) struct DiffColourTests {
    @Test func diffColoursResolveFromTheAssetCatalog() {
        for color in [Color.diffAdded, Color.diffRemoved] {
            let resolved = color.resolve(in: EnvironmentValues())
            #expect(resolved.green + resolved.red + resolved.blue > 0.3)
            #expect(resolved.opacity == 1)
        }
    }
}
