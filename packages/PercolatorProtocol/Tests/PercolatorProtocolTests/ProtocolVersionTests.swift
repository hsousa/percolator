import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsSix() {
    #expect(ProtocolVersion.current == 6)
}
