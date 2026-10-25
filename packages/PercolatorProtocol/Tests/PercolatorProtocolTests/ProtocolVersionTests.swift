import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsTwentyFive() {
    #expect(ProtocolVersion.current == 25)
}
