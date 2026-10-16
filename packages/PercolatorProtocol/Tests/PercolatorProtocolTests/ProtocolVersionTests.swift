import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsTwo() {
    #expect(ProtocolVersion.current == 2)
}
