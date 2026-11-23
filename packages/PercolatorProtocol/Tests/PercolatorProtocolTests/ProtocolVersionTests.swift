import Testing
@testable import PercolatorProtocol

@Test(.timeLimit(.minutes(1))) func protocolVersionIsPinned() {
    #expect(ProtocolVersion.current == 124)
}
