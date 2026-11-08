import Foundation
import Testing
@testable import PercolatorClient

@Test(.timeLimit(.minutes(1))) func connectingToMissingSocketFails() async {
    await #expect(throws: (any Error).self) {
        _ = try await DaemonClient.connect(socketPath: URL(fileURLWithPath: "/tmp/percolator-missing-\(UUID().uuidString.prefix(6)).sock"), clientKind: .test)
    }
}
