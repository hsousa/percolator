import Foundation
import Observation
import PercolatorProtocol

/// What one simulator view shows (#290), driven by its `SimulatorSession`'s attachment: This Mac maps the daemon's frame
/// ring (`.ring`, the view rebinds on `generation`); a remote host streams video over a `SimulatorLane` (`.lane`) with
/// the decoder retry policy: a lane ending `.decodeFailed` reopens once with `[.h264]` (`.retryingH264`), failing again
/// is `.failed` until `retry()`. Superseding is client-local: another view of this connection opening a lane on the same
/// stream id ends ours `.superseded` (`DaemonClient.openSimulatorLane`) → `.elsewhere` until `retry()` (which takes it
/// back). Daemon stops: `stalled` reopens (at most `maxStallReopens` in a row, reset by `.streaming`), then `.failed`;
/// `unsupported` → `.failed`; `detached`/`normal` wait for the session's next attachment. Every lane change runs one at a
/// time on one serial chain (attachment changes, lane states, `retry`, `stop`).
@MainActor @Observable
public final class SimulatorStream {
    public enum Mode: Equatable, Sendable {
        /// No attachment yet / reconnecting / the lane stopped.
        case waiting
        /// This Mac: map the ring `name`; rebind whenever `generation` changes (a re-attach).
        case ring(name: String, generation: Int)
        /// Remote: video over the lane on `streamID` into the sink.
        case lane(streamID: UInt32)
        /// Attached without a picture (not booted, no framebuffer, or no sink).
        case noPicture
    }

    public enum Decode: Equatable, Sendable {
        case ok
        /// 3 decode failures: restarted once with `[.h264]` (kept until `retry()` or a new attachment).
        case retryingH264
        /// Failed again on H.264, stalled past the reopens, or `unsupported`: nothing restarts until `retry()`.
        case failed
        /// Another view of this connection took the stream (client-local supersede): until `retry()`.
        case elsewhere
    }

    public private(set) var mode: Mode = .waiting
    public private(set) var decode: Decode = .ok

    private struct Shown: Sendable {
        var attachment: SimulatorAttached?
        var generation: Int
    }

    private struct OpenLane {
        let lane: SimulatorLane
        let source: any SimulatorSource
        let prefs: [SimulatorCodec]
        let seq: Int
    }

    @ObservationIgnored private let session: SimulatorSession
    @ObservationIgnored private let isLocal: Bool
    @ObservationIgnored private let sink: (any SimulatorFrameSink)?
    @ObservationIgnored private let provider: @MainActor () -> (any SimulatorSource)?
    @ObservationIgnored private let codecPrefs: [SimulatorCodec]
    @ObservationIgnored private let maxLongSide: UInt16
    @ObservationIgnored private var observing: Task<Void, Never>?
    /// The serial chain's last link.
    @ObservationIgnored private var tail: Task<Void, Never>?
    @ObservationIgnored private var stopped = true
    /// The attachment last applied (nil: none).
    @ObservationIgnored private var shown: Shown?
    @ObservationIgnored private var open: OpenLane?
    @ObservationIgnored private var laneStates: Task<Void, Never>?
    /// Bumps per opened lane: states of a closed lane are ignored.
    @ObservationIgnored private var laneSeq = 0
    /// Reopens after `stalled` since the last `.streaming` (or attachment / `retry`).
    @ObservationIgnored private var stallReopens = 0
    /// A ring-owner re-attach from this stream is in flight: later reports coalesce into it.
    @ObservationIgnored private var reattaching = false

    /// Reopens after consecutive `stalled` stops before `decode = .failed`.
    static let maxStallReopens = 2

    private static let clock: @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds / 1000 }

    public init(session: SimulatorSession, isLocal: Bool, sink: (any SimulatorFrameSink)?,
                source: @escaping @MainActor () -> (any SimulatorSource)?,
                codecPrefs: [SimulatorCodec] = [.hevc, .h264], maxLongSide: UInt16 = 0) {
        self.session = session
        self.isLocal = isLocal
        self.sink = sink
        provider = source
        self.codecPrefs = codecPrefs
        self.maxLongSide = maxLongSide
    }

    /// Follows the session's attachment (and `attachGeneration`) and drives `mode` and the lane.
    public func start() {
        guard observing == nil else { return }
        stopped = false
        let changes = Observations { [session] in Shown(attachment: session.attachment, generation: session.attachGeneration) }
        observing = Task { [weak self] in
            for await change in changes {
                guard let self else { return }
                await self.perform { await $0.apply(change) }.value
            }
        }
    }

    /// Stops following and closes the lane (once).
    public func stop() async {
        stopped = true
        observing?.cancel()
        observing = nil
        // On the chain: a `start()` during this stop applies its attachment after the reset, never before it.
        await perform { stream in
            await stream.closeLane()
            stream.shown = nil
            stream.mode = .waiting
        }.value
    }

    /// Ring owner duty: the daemon replaced the ring (re-attach; `generation` bumps so the view rebinds). Coalesced: see
    /// `reattach()`.
    public func ringReplaced() { reattach() }

    /// Ring owner duty: the ring went away (re-attach). Coalesced: see `reattach()`.
    public func ringLost() { reattach() }

    /// Manual Retry: decode back to `.ok`, a fresh lane with the default prefs.
    public func retry() {
        perform { stream in
            guard !stream.stopped else { return }
            stream.decode = .ok
            stream.stallReopens = 0
            guard let attachment = stream.shown?.attachment, stream.wantsLane(attachment) else { return }
            await stream.closeLane()
            await stream.openLane(prefs: stream.codecPrefs, for: attachment)
        }
    }

    // MARK: Chain

    @discardableResult
    private func perform(_ work: @escaping @MainActor (SimulatorStream) async -> Void) -> Task<Void, Never> {
        let previous = tail
        let next = Task { [weak self] in
            await previous?.value
            guard let self else { return }
            await work(self)
        }
        tail = next
        return next
    }

    /// Skipped while one from this stream is in flight, and while re-attaching can't help: an attach refusal stands
    /// (`attachError`), the worker is fused (Recover's job), or the device isn't booted (the session attaches at boot).
    private func reattach() {
        guard !stopped, !reattaching, session.attachError == nil, session.deviceState?.status != .fused,
              session.device?.state == .booted else { return }
        reattaching = true
        let session = session
        Task { [weak self] in
            await session.reattach()
            self?.reattaching = false
        }
    }

    private func wantsLane(_ attachment: SimulatorAttached) -> Bool {
        !isLocal && attachment.width > 0 && attachment.height > 0
    }

    private func apply(_ change: Shown) async {
        guard !stopped else { return }
        guard let attachment = change.attachment else {
            await closeLane()
            shown = nil
            decode = .ok
            mode = .waiting
            return
        }
        // The same attachment again (a coalesced or repeated observation): nothing to redo.
        if let shown, shown.attachment != nil, shown.generation == change.generation { return }
        // A new attachment is a new daemon lane (stream ids are stable per connection and udid; the lane is not).
        shown = change
        decode = .ok
        stallReopens = 0
        await closeLane()
        if isLocal {
            if let ring = attachment.ringName {
                mode = .ring(name: ring, generation: change.generation)
            } else {
                mode = .noPicture
            }
        } else if wantsLane(attachment) {
            await openLane(prefs: codecPrefs, for: attachment)
        } else {
            mode = .noPicture
        }
    }

    private func openLane(prefs: [SimulatorCodec], for attachment: SimulatorAttached) async {
        guard let sink else {
            mode = .noPicture
            return
        }
        guard let source = provider() else {
            mode = .waiting
            return
        }
        laneSeq += 1
        let seq = laneSeq
        let lane = await source.openSimulatorLane(
            streamID: attachment.streamID, sink: sink, maxLongSide: maxLongSide, codecPrefs: prefs, clock: Self.clock,
            restartOnDecodeFailure: false)
        open = OpenLane(lane: lane, source: source, prefs: prefs, seq: seq)
        laneStates = Task { [weak self] in
            for await state in lane.states {
                guard let self else { return }
                self.perform { await $0.laneChanged(state, seq: seq) }
            }
        }
        mode = .lane(streamID: attachment.streamID)
        await lane.start()
    }

    private func closeLane() async {
        laneStates?.cancel()
        laneStates = nil
        guard let current = open else { return }
        open = nil
        await current.source.closeSimulatorLane(current.lane)
    }

    private func laneChanged(_ state: SimulatorLaneState, seq: Int) async {
        guard !stopped, let current = open, current.seq == seq else { return }
        switch state {
        case .decodeFailed:
            await closeLane()
            if current.prefs != [.h264], let attachment = shown?.attachment {
                decode = .retryingH264
                await openLane(prefs: [.h264], for: attachment)
            } else {
                decode = .failed
            }
        case .stopped(.superseded):
            await closeLane()
            decode = .elsewhere
        case .stopped(.stalled):
            await closeLane()
            if stallReopens < Self.maxStallReopens, let attachment = shown?.attachment {
                stallReopens += 1
                await openLane(prefs: current.prefs, for: attachment)
            } else {
                decode = .failed
            }
        case .stopped(.unsupported):
            await closeLane()
            decode = .failed
        case .stopped(.normal), .stopped(.detached):
            await closeLane()
            mode = .waiting
        case .streaming:
            stallReopens = 0
        case .idle, .starting:
            break
        }
    }
}
