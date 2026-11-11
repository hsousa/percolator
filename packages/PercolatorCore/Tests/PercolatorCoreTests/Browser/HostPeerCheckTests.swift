import Darwin
import Testing

@testable import PercolatorCore

extension HostPeerCheck {
    /// Test rigs: the listener is the test process itself, never the spawned script.
    static let anyPeer = HostPeerCheck { _ in { _ in true } }
}

/// The real peer check (#483) on a socketpair, whose far end is this process.
@Suite(.timeLimit(.minutes(1)))
struct HostPeerCheckTests {
    /// Runs `body` with one end of a connected Unix socketpair (peer = this process).
    private static func withPair(_ body: (Int32) throws -> Void) throws {
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        try body(fds[0])
    }

    @Test func thePeerThatIsTheSpawnedProcessPasses() throws {
        try Self.withPair { fd in #expect(HostPeerCheck.spawnedHost.forHost(getpid())(fd)) }
    }

    @Test func aPeerWithAnotherPidFails() throws {
        try Self.withPair { fd in #expect(!HostPeerCheck.spawnedHost.forHost(getppid())(fd)) }
    }

    /// The host's pid was recycled by another process: same pid, different start time.
    @Test func aRecycledPidFails() throws {
        let ours = try #require(HostPeer.startTime(of: getpid()))
        try Self.withPair { fd in
            #expect(HostPeer.matches(fd, pid: getpid(), startTime: ours))
            #expect(!HostPeer.matches(fd, pid: getpid(), startTime: ours &+ 1))
        }
    }

    /// A host that was already gone at spawn time (no start time) never matches.
    @Test func aHostWithoutAStartTimeFails() throws {
        try Self.withPair { fd in #expect(!HostPeer.matches(fd, pid: getpid(), startTime: nil)) }
    }

    @Test func aDescriptorThatIsNotAConnectedSocketFails() throws {
        let ours = HostPeer.startTime(of: getpid())
        #expect(!HostPeer.matches(-1, pid: getpid(), startTime: ours))
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        defer { close(fd) }
        #expect(!HostPeer.matches(fd, pid: getpid(), startTime: ours))
    }

    @Test func noStartTimeForAPidThatDoesNotExist() {
        #expect(HostPeer.startTime(of: 999_999) == nil)
        #expect(HostPeer.startTime(of: getpid()) != nil)
    }
}
