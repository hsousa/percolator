import Foundation
import Testing
import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct PairingCodeTests {
    @Test func sameHashGivesTheSameSixDigits() {
        let hash = Data((0..<32).map { UInt8($0 &* 7) })
        let code = PairingCode.code(handshakeHash: hash)
        #expect(code == PairingCode.code(handshakeHash: hash))
        #expect(code.count == 6 && code.allSatisfy(\.isNumber))
    }

    @Test func usesTheFirstFourBytesBigEndianModAMillion() {
        // 0x000F4240 = 1_000_000 -> 0; 0x000F4241 -> 1; 0x00000007 -> "000007"
        #expect(PairingCode.code(handshakeHash: Data([0x00, 0x0F, 0x42, 0x40, 0xFF])) == "000000")
        #expect(PairingCode.code(handshakeHash: Data([0x00, 0x0F, 0x42, 0x41])) == "000001")
        #expect(PairingCode.code(handshakeHash: Data([0, 0, 0, 7] + [UInt8](repeating: 9, count: 28))) == "000007")
        #expect(PairingCode.code(handshakeHash: Data([0xFF, 0xFF, 0xFF, 0xFF])) == String(format: "%06d", Int(UInt32.max % 1_000_000)))
    }

    @Test func differentHashesUsuallyDiffer() {
        #expect(PairingCode.code(handshakeHash: Data([0, 0, 1, 0])) != PairingCode.code(handshakeHash: Data([0, 0, 2, 0])))
    }

    @Test func shortHashStillGivesSixDigits() {
        #expect(PairingCode.code(handshakeHash: Data()) == "000000")
        #expect(PairingCode.code(handshakeHash: Data([5])) == "000005")
    }
}
