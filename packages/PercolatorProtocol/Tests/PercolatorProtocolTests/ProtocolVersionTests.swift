import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsTwenty() {
    #expect(ProtocolVersion.current == 20)
}
