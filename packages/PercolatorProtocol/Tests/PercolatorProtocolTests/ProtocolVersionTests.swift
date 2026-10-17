import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsSeven() {
    #expect(ProtocolVersion.current == 7)
}
