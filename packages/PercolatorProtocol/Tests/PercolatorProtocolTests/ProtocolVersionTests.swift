import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsOne() {
    #expect(ProtocolVersion.current == 1)
}
