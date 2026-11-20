import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// One host's auto-renamed titles typing in (#233, `TitleReveal`): follows the store's sessions from `start()`, and
/// the sidebar row and the window title both ask it what a session's title shows, so they type together. A view
/// passes whether text motion is on for it (`Motion.animatesText`): off, the name shows whole.
@Observable @MainActor public final class TitleRevealCenter {
    /// Not observed: every session list moves it. Views observe `typing` (which titles type) and `frame` (ticks, read
    /// by typing titles only), so a title that isn't typing never wakes (#634).
    @ObservationIgnored private var reveal = TitleReveal<SessionID>()
    /// The titles typing now.
    private var typing: Set<SessionID> = []
    /// Bumped per typed character: views reading a typing title redraw.
    private var frame = 0
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: () -> Duration
    @ObservationIgnored private var watch: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    /// Session lists observed so far (tests).
    @ObservationIgnored private(set) var observedCount = 0

    public init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
        now = MotionTime.elapsed(on: clock)
    }

    isolated deinit {
        watch?.cancel()
        ticker?.cancel()
    }

    /// What session `id`'s title shows now for `name` (its current name): `name`, or the part typed so far.
    public func title(for id: SessionID, name: String, animated: Bool) -> String {
        // Only a typing title reads the ticks: the other rows and windows never wake per character.
        guard animated, typing.contains(id) else { return name }
        _ = frame
        return reveal.shown(id, name: name, at: now())
    }

    /// Follows `store`'s session names until `stop()`.
    public func start(store: DaemonStore) {
        // The narrow read (#636): only a name, a pending mark or membership wakes it.
        start { [weak store] in store?.sessionNames ?? [:] }
    }

    /// Follows `names` (observed) until `stop()`.
    func start(names: @escaping @MainActor @Sendable () -> [SessionID: SessionNameFacts]) {
        watch?.cancel()
        let sessions = Observations {
            names().mapValues { TitleReveal<SessionID>.Entry(name: $0.name, pending: $0.pending) }
        }
        watch = Task { [weak self] in
            for await entries in sessions {
                guard let self else { return }
                self.observe(entries)
            }
        }
    }

    public func stop() {
        watch?.cancel()
        watch = nil
        ticker?.cancel()
        ticker = nil
    }

    /// The sessions as they are now (`start` feeds it; tests call it).
    func observe(_ sessions: [SessionID: TitleReveal<SessionID>.Entry]) {
        observedCount += 1
        let wasTyping = !reveal.typing.isEmpty
        reveal.observe(sessions, at: now())
        if !reveal.typing.isEmpty || wasTyping { frame += 1 }
        updateTyping()
        scheduleTick()
    }

    /// Some title types now (tests).
    var isTyping: Bool { reveal.isTyping(at: now()) }

    /// `typing` = the titles still typing, written only when that changes.
    private func updateTyping() {
        let at = now()
        let current = Set(reveal.typing.filter { reveal.isTyping($0.key, at: at) }.keys)
        if current != typing { typing = current }
    }

    private func scheduleTick() {
        ticker?.cancel()
        guard let delay = reveal.nextChange(at: now()) else {
            ticker = nil
            return
        }
        ticker = Task { [weak self, clock] in
            do { try await clock.sleep(for: delay) } catch { return }
            guard let self else { return }
            self.frame += 1
            self.updateTyping()
            self.scheduleTick()
        }
    }
}
