import Foundation
@testable import PercolatorCore
import Synchronization

/// Scriptable host media channel for daemon tests (#317).
final class FakeHostMedia: BrowserHostMediaConnection {
    let records: AsyncStream<HostMediaRecord>
    private let continuation: AsyncStream<HostMediaRecord>.Continuation
    private let state = Mutex<(sent: [HostMediaControl], closed: Bool, refuse: (@Sendable (HostMediaControl) -> Bool)?)>(([], false, nil))

    init() { (records, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded) }

    func send(_ control: HostMediaControl) async throws {
        try state.withLock { s in
            guard !s.closed else { throw BrowserHostError.unavailable("media closed") }
            // Like `UnixSocketMediaConnection`'s local `isValid` refusal: nothing written, the connection stays.
            if s.refuse?(control) == true { throw BrowserHostError.host(code: "invalidRequest", message: "bad media control") }
            s.sent.append(control)
        }
    }

    func close() async {
        state.withLock { $0.closed = true }
        continuation.finish()
    }

    /// Host side: one frame for `sid`.
    func emit(_ sid: String, keyframe: Bool = false, refresh: Bool = false, ltr: UInt64 = 0, bytes: Int = 1000,
              width: UInt16 = 1280, height: UInt16 = 720, pts: UInt64 = 0) {
        let payload = keyframe ? Self.keyframePayload(bytes: bytes) : Self.nal(0x41, [UInt8](repeating: 3, count: max(1, bytes - 5)))
        let flags: UInt8 = (keyframe ? HostMediaRecord.keyframe : 0) | (refresh ? HostMediaRecord.refresh : 0)
        continuation.yield(HostMediaRecord(sid: sid, flags: flags, ptsUs: pts, width: width, height: height, ltr: ltr, crop: nil, payload: payload))
    }

    /// SPS + PPS + IDR, about `bytes` long (what `emit(keyframe: true)` sends).
    static func keyframePayload(bytes: Int) -> Data {
        nal(0x67, [1]) + nal(0x68, [2]) + nal(0x65, [UInt8](repeating: 7, count: max(1, bytes - 12)))
    }

    /// Host side: any record as is.
    func emitRaw(_ record: HostMediaRecord) { continuation.yield(record) }

    /// Controls matching `predicate` are refused locally (`.host(invalidRequest)`), the rest sent.
    func refuse(_ predicate: @escaping @Sendable (HostMediaControl) -> Bool) { state.withLock { $0.refuse = predicate } }

    /// Sends throw from now on (the connection broke) while records stay open.
    func failSends() { state.withLock { $0.closed = true } }

    func end(_ sid: String, reason: String) {
        continuation.yield(HostMediaRecord(sid: sid, flags: HostMediaRecord.ended, ptsUs: 0, width: 0, height: 0, ltr: 0, crop: nil, payload: Data(reason.utf8)))
    }

    /// Host connection dropped.
    func drop() { continuation.finish() }

    var sent: [HostMediaControl] { state.withLock { $0.sent } }
    var isClosed: Bool { state.withLock { $0.closed } }

    static func nal(_ type: UInt8, _ body: [UInt8]) -> Data {
        let n = UInt32(body.count + 1)
        return Data([UInt8(n >> 24), UInt8(n >> 16 & 0xFF), UInt8(n >> 8 & 0xFF), UInt8(n & 0xFF), type] + body)
    }
}
