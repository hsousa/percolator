import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsThree() {
    #expect(ProtocolVersion.current == 3)
}
