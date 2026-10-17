import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsFour() {
    #expect(ProtocolVersion.current == 4)
}
