import Foundation
import PercolatorProtocol

/// 2D device frames (#351): `deviceStates()` carries each attached device's frame metadata, `simulator.frameImage`
/// serves the PNG by frame id.
extension SimulatorService {
    struct FrameKey: Hashable, Sendable {
        let deviceType: String
        let foldable: Bool
    }

    struct FrameResolution {
        let token: UUID
        let task: Task<[ResolvedFrame], Never>
    }

    /// An empty result (Xcode assets missing, a render that failed) is retried after this long.
    static let frameRetry = Duration.seconds(60)

    /// `udid`'s frames: device type from the provider's last list (no `simctl` here; the state hub lists before every
    /// `deviceStates`), foldable = the cached hello has `fold`. Resolved once per key (joined while in flight); `[]` when
    /// the type is unknown or has no usable chrome.
    func resolvedFrames(udid: String, foldable: Bool) async -> [ResolvedFrame] {
        guard let deviceType = await provider.deviceType(of: udid) else { return [] }
        let key = FrameKey(deviceType: deviceType, foldable: foldable)
        if let resolution = frameResolutions[key] { return await resolution.task.value }
        let chrome = chrome
        let task = Task { await chrome.frames(deviceType: deviceType, foldable: foldable) }
        let resolution = FrameResolution(token: UUID(), task: task)
        frameResolutions[key] = resolution
        let frames = await task.value
        if frames.isEmpty { forgetFrameResolution(key, token: resolution.token) }
        return frames
    }

    /// Drops an empty resolution after `frameRetry` so the next `deviceStates` asks again (a chrome that appears later,
    /// e.g. Xcode installed while the daemon runs); a resolution replaced meanwhile is left alone.
    private func forgetFrameResolution(_ key: FrameKey, token: UUID) {
        let clock = frameClock
        Task {
            try? await clock.sleep(for: Self.frameRetry)
            if frameResolutions[key]?.token == token { frameResolutions[key] = nil }
        }
    }

    /// Whether a hello saw the device's screens: only then is `fold` in it trustworthy. A hello answered before the
    /// device booted (or by `UnavailableWorker`) lists no `framebuffer` and no `fold`, so a Duo would resolve as one
    /// `.main` frame; no frames are resolved (or kept) until a hello with `framebuffer` (`rederiveCapabilities`).
    static func knowsScreens(_ capabilities: Set<String>) -> Bool { capabilities.contains("framebuffer") }

    /// `deviceStates`' `frames`: nil when there are none or the screens aren't known yet (`knowsScreens`).
    func frameStates(udid: String, capabilities: Set<String>) async -> [SimulatorFrame]? {
        guard Self.knowsScreens(capabilities) else { return nil }
        let frames = await resolvedFrames(udid: udid, foldable: capabilities.contains("fold")).map(\.frame)
        return frames.isEmpty ? nil : frames
    }

    /// `deviceStates`' `litScreen`: the foldable's lit screen as its worker last reported it (fold/foldStatus/pose);
    /// nil without a fold record or before the worker named a screen.
    func litScreen(udid: String) -> SimulatorFrameScreen? {
        folds[udid]?.innerLit.map { $0 ? .inner : .cover }
    }

    /// The PNG of `params.frameID`, one of the attached device's current frames. `notFound` for a udid not attached
    /// (or warm) and for an id that isn't one of its frames (stale: the client re-reads the pushed state).
    func frameImage(_ params: SimulatorFrameImageParams) async throws -> SimulatorFrameImage {
        guard let capabilities = attachedCapabilities(udid: params.udid) else {
            throw ProtocolError(code: .notFound, message: "No such attached simulator")
        }
        guard Self.knowsScreens(capabilities) else { throw ProtocolError(code: .notFound, message: "No such device frame") }
        let frames = await resolvedFrames(udid: params.udid, foldable: capabilities.contains("fold"))
        guard let match = frames.first(where: { $0.frame.id == params.frameID }) else {
            throw ProtocolError(code: .notFound, message: "No such device frame")
        }
        return SimulatorFrameImage(png: match.png)
    }
}
