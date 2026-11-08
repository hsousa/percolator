import Foundation
import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct Base64URLTests {
    @Test func roundTripsWithoutPaddingOrUnsafeCharacters() {
        let data = Data([0xfb, 0xff, 0xfe, 0x00, 0x10])
        let text = data.base64URL
        #expect(text == "-__-ABA")
        #expect(Data(base64URL: text) == data)
        #expect(Data(base64URL: "") == Data())
    }

    @Test func rejectsPaddingStandardAlphabetAndGarbage() {
        for bad in ["-__-ABA=", "+//+ABA", "ab cd", "a", "é", "AB", "AC", "ab\ncd", "AAAA\n"] { #expect(Data(base64URL: bad) == nil, "\(bad)") }
    }
}
