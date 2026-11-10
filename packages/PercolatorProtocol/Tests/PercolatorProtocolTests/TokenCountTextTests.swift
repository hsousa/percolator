import PercolatorProtocol
import Testing

@Suite(.timeLimit(.minutes(1))) struct TokenCountTextTests {
    @Test func countsAreCompact() {
        #expect(TokenCountText.compact(0) == "0")
        #expect(TokenCountText.compact(950) == "950")
        #expect(TokenCountText.compact(1_500) == "1.5k")
        #expect(TokenCountText.compact(8_066) == "8.1k")
        #expect(TokenCountText.compact(9_960) == "10k", "rounding up to 10 drops the decimal")
        #expect(TokenCountText.compact(27_839) == "28k")
        #expect(TokenCountText.compact(119_000) == "119k")
        #expect(TokenCountText.compact(1_000_000) == "1M")
        #expect(TokenCountText.compact(1_500_000) == "1.5M")
    }
}
