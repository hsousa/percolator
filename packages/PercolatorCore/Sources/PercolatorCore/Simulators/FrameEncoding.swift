import Foundation
import PercolatorProtocol

/// One video encoder session = one encoded stream (`VideoEncodeLane` shares it between subscribers with equal
/// parameters). `configure` may be called again (ring size or epoch changed): the next frame after it is a keyframe.
protocol FrameEncoding: Sendable {
    /// Picks a codec from `codecPrefs` and sets the output size (`width`×`height`, already scaled and even). Throws when
    /// no codec is usable (the lane answers `stop(.unsupported)`).
    func configure(codecPrefs: [SimulatorCodec], width: Int, height: Int) async throws -> EncoderConfig
    /// Encodes one BGRA ring snapshot (`width`×`height` source pixels, scaled to the configured size). nil = the encoder
    /// produced nothing for this frame (dropped).
    func encode(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int, ptsUs: UInt64, forceKeyframe: Bool) async throws -> EncodedFrame?
    /// Ends the session; idempotent. `VideoEncodeLane.detach` awaits its pump first, but a group released while the
    /// pump is inside `encode` (last subscriber left, supersede to another group) stops the encoder with that `encode`
    /// still running or just cancelled: `stop` must tolerate it, and the late `encode` must not crash after `stop`.
    func stop() async
}

struct EncoderConfig: Equatable, Sendable {
    var codec: SimulatorCodec
    var pixelWidth: Int
    var pixelHeight: Int
    /// AVCC/HVCC parameter sets (SPS/PPS, VPS/SPS/PPS), sent in the lane's `config`.
    var parameterSets: [Data]
}

struct EncodedFrame: Equatable, Sendable {
    /// Length-prefixed NAL units.
    var payload: Data
    var keyframe: Bool
}

typealias FrameEncoderFactory = @Sendable () -> any FrameEncoding

/// The fallback for tests and hosts without a usable encoder (production uses `VideoToolboxEncoder`): every
/// `configure` throws, so a lane `start` is answered `stop(.unsupported)`.
struct UnavailableEncoder: FrameEncoding {
    func configure(codecPrefs: [SimulatorCodec], width: Int, height: Int) async throws -> EncoderConfig {
        throw ProtocolError(code: .simulatorUnavailable, message: "No video encoder is available")
    }

    func encode(_ pixels: Data, width: Int, height: Int, bytesPerRow: Int, ptsUs: UInt64, forceKeyframe: Bool) async throws -> EncodedFrame? {
        nil
    }

    func stop() async {}
}

/// What a lane reads frames from: a worker's frame ring (`ServiceRingSource`), faked in tests.
protocol RingSource: AnyObject, Sendable {
    /// The latest published frame (copied), or nil (nothing published yet, closed, or every read raced the writer).
    func latest() -> FrameRing.Snapshot?
    /// The ring's publish counter: unchanged = nothing new to encode.
    var frameCounter: UInt64 { get }
    /// The epoch of the ring currently mapped.
    var epoch: UInt32 { get }
    /// Follows a replaced ring (the worker resized or restarted): true when a new ring is now mapped (the lane then
    /// sends every subscriber a new `config` and a keyframe).
    func refresh() async -> Bool
    /// Watchdog stage 2: whether the worker feeding this ring runs (false: crashed/restarting, fused, stopped, gone;
    /// rebuilding encoders against its ring is pointless).
    func workerRunning() async -> Bool
    /// Watchdog, every tick: the service's currently recorded ring is another one than the mapped (e.g. a client
    /// re-attach recorded a new ring after the watchdog went quiet): map it. True = swapped (like `refresh`).
    func followRecorded() async -> Bool
    /// Watchdog stage 3: re-reads the service's current ring even when the mapped one isn't marked stale (a crashed
    /// worker never retires its ring) and maps it if new; true = a new ring is mapped (the lane reconfigures).
    func remap() async -> Bool
    /// Unmaps; never unlinks (the service owns the name).
    func close()
}

extension RingSource {
    /// Default (fakes): the recorded ring never changes behind the mapped one.
    func followRecorded() async -> Bool { false }
}
