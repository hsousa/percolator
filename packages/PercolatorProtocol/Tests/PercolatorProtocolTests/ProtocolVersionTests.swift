import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsTwentyFour() {
    #expect(ProtocolVersion.current == 24)
}
