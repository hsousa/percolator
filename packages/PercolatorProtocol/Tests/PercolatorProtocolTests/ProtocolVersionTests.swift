import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsNine() {
    #expect(ProtocolVersion.current == 9)
}
