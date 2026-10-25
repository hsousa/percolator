import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsTwentyThree() {
    #expect(ProtocolVersion.current == 23)
}
