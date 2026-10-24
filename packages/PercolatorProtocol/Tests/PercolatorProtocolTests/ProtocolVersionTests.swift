import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsTwentyTwo() {
    #expect(ProtocolVersion.current == 22)
}
