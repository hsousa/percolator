import Testing
@testable import PercolatorProtocol

@Suite(.timeLimit(.minutes(1))) struct SocketPathLimitTests {
    @Test func limitIsSunPathMinusNul() {
        #expect(PercolatorHome.maxSocketPathBytes == 103)
    }

    @Test(.timeLimit(.minutes(1)))
    func connectRefusesAnOverLongPathBeforeDialling() async {
        let path = "/tmp/" + String(repeating: "a", count: 99)
        #expect(path.utf8.count == 104)
        await #expect(throws: FramedConnectionError.socketPathTooLong(path: path, bytes: 104, limit: 103)) {
            _ = try await FramedConnection.connect(unixPath: path)
        }
    }
}
