import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsFive() {
    #expect(ProtocolVersion.current == 5)
}
