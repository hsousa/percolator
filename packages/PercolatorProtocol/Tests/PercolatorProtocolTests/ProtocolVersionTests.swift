import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsEleven() {
    #expect(ProtocolVersion.current == 11)
}
