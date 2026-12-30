/// Which video one viewer gets (#1528): full colour (HEVC 4:4:4) on a link that carries it, else low-latency H.264 (4:2:0).
/// Pure: time is `now`, the caller's clock reading. Down at once, up only after a stable while, so a link at the edge
/// doesn't switch back and forth (each switch costs a keyframe).
struct BrowserVideoTier: Sendable {
    struct Limits: Sendable, Equatable {
        /// 4:4:4 is worse than 4:2:0 at 4 Mbit/s and better at 16 (measured in #1528).
        var upBitrate = 16_000_000
        var downBitrate = 10_000_000
        /// How long the link must be good before going up; doubles with each step down, up to `maxWait`.
        var wait: Duration = .seconds(3)
        var maxWait: Duration = .seconds(60)
        /// Full colour kept this long: the next step down starts from `wait` again.
        var forgiveAfter: Duration = .seconds(60)
    }

    let limits: Limits
    private(set) var isFullColour = false
    /// The viewer decodes it and the host has not failed to encode it.
    private var available: Bool
    private var wait: Duration
    private var goodSince: Duration?
    private var upSince: Duration = .zero
    private var giveUps = 0
    /// The viewer had full colour a moment ago: the first step up needs no stable while.
    private var resumes: Bool

    init(available: Bool, resumes: Bool = false, limits: Limits = Limits()) {
        self.available = available
        self.resumes = resumes
        self.limits = limits
        wait = limits.wait
    }

    /// True = `isFullColour` changed: the caller starts another encoder. `giveUps`, `carries`, `isMoving` = the sender's; a
    /// settled page never goes up (its lossless still is already there).
    mutating func update(bitrate: Int, giveUps count: Int, carries: Bool, isMoving: Bool, now: Duration) -> Bool {
        let gaveUp = count != giveUps
        giveUps = count
        guard available else { return false }
        if isFullColour {
            if now - upSince >= limits.forgiveAfter { wait = limits.wait }
            guard gaveUp || bitrate < limits.downBitrate else { return false }
            isFullColour = false
            goodSince = nil
            wait = min(limits.maxWait, wait * 2)
            return true
        }
        if gaveUp { resumes = false }
        guard !gaveUp, carries, bitrate >= limits.upBitrate else {
            goodSince = nil
            return false
        }
        let since = goodSince ?? now
        goodSince = since
        guard isMoving, resumes || now - since >= wait else { return false }
        isFullColour = true
        resumes = false
        upSince = now
        return true
    }

    /// The host can't encode it: H.264 from now on.
    mutating func encoderFailed() {
        available = false
        restarted()
    }

    /// A new host or page: H.264 first (a process's first VideoToolbox session must not be HEVC, `encoder.h`).
    mutating func restarted() {
        isFullColour = false
        goodSince = nil
    }
}
