import Testing
@testable import PercolatorProtocol

@Test func protocolVersionIsPinned() {
    #expect(ProtocolVersion.current == 62)
}
