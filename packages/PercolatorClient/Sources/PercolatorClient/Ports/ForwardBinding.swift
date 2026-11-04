import Foundation

/// Which local ports a forward may bind, in order (#278): the remote port's own number, then the fallback range, then any.
struct ForwardBinding: Equatable, Sendable {
    var sameLocalPort: Bool
    var fallback: ClosedRange<UInt16>?

    /// Most fallback ports tried before giving up on the range.
    static let maxFallbackAttempts = 100

    /// Local ports to try for `remotePort`, ending in `0` (= any free port). The fallback order is a shuffle seeded by
    /// `remotePort`: deterministic, and different remote ports do not all fight over the range's low end.
    func candidates(remotePort: UInt16) -> [UInt16] {
        var list: [UInt16] = []
        if sameLocalPort { list.append(remotePort) }
        if let fallback {
            var pool = fallback.filter { !list.contains($0) }
            var rng = SplitMix64(seed: UInt64(remotePort))
            let take = min(Self.maxFallbackAttempts, pool.count)
            // Partial Fisher-Yates: only the first `take` positions are needed.
            for index in 0..<take {
                pool.swapAt(index, index + Int(rng.next() % UInt64(pool.count - index)))
            }
            list += pool.prefix(take)
        }
        list.append(0)
        return list
    }
}

struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
