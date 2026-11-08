import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct TintHexTests {
    /// One built-in default shared by the daemon (`ResolvedConfig`) and clients (`ProjectTint.shown`): normalized crimson.
    @Test func theBuiltInDefaultIsNormalizedCrimson() {
        #expect(TintHex.builtInDefault == "#B3122E")
        #expect(TintHex.normalized(TintHex.builtInDefault) == TintHex.builtInDefault)
    }

    @Test func acceptsExactlyHashAndSixAsciiHexDigitsAndUppercasesThem() {
        #expect(TintHex.normalized("#b3122e") == "#B3122E")
        #expect(TintHex.normalized("#B3122E") == "#B3122E")
        for bad in ["", "B3122E", "#B312", "#B3122E0", "#GGGGGG", " #B3122E", "#B3122E ", "red", "＃B3122E", "#Ｂ3122E"] {
            #expect(TintHex.normalized(bad) == nil, "\(bad)")
        }
    }

    @Test func componentsAreFractionsOfFullIntensity() throws {
        let white = try #require(TintHex.components("#FFFFFF"))
        #expect(white.red == 1 && white.green == 1 && white.blue == 1)
        let crimson = try #require(TintHex.components("#B3122E"))
        #expect(abs(crimson.red - 179.0 / 255) < 0.0001)
        #expect(abs(crimson.green - 18.0 / 255) < 0.0001)
        #expect(abs(crimson.blue - 46.0 / 255) < 0.0001)
        #expect(TintHex.components("nope") == nil)
    }
}
