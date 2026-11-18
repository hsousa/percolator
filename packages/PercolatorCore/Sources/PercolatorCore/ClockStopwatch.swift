extension Clock where Duration == Swift.Duration {
    /// Time elapsed on this clock since the call. An `any Clock<Duration>` has no instant a caller can keep, so a delay or
    /// grace measured on an injected clock keeps this instead (tests: `ManualClock`).
    func stopwatch() -> @Sendable () -> Duration {
        let start = now
        return { start.duration(to: self.now) }
    }
}
