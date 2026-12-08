import Foundation
import Observation
import PercolatorProtocol

/// What `SlotSimulatorDetailModel` needs from a daemon connection. `DaemonClient` is the real one; tests script their own.
public protocol SlotSimulatorDetailSource: AnyObject, Sendable {
    func slotSimulatorSamples(udid: String) async throws -> [SlotTimelineSample]
    func slotSimulatorScreenshot(udid: String) async throws -> SlotSimulatorScreenshot
}

extension DaemonClient: SlotSimulatorDetailSource {}

/// What a booted simulator's detail asks for while it shows (#1308): its samples and a still of its screen, each now and
/// every `interval`, until `run` is cancelled. The two don't wait for each other.
@MainActor @Observable
public final class SlotSimulatorDetailModel {
    public struct Picture: Equatable, Sendable {
        public var jpeg: Data
        public var takenAt: Date

        public init(jpeg: Data, takenAt: Date) {
            self.jpeg = jpeg
            self.takenAt = takenAt
        }
    }

    public static let interval = Duration.seconds(5)

    public private(set) var samples: [SlotTimelineSample] = []
    /// nil before the first answer and after a failed one.
    public private(set) var picture: Picture?
    public private(set) var foregroundBundleID: String?

    @ObservationIgnored private let udid: String
    @ObservationIgnored private let source: @MainActor () -> (any SlotSimulatorDetailSource)?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(
        udid: String, source: @escaping @MainActor () -> (any SlotSimulatorDetailSource)?,
        clock: any Clock<Duration> = ContinuousClock(), now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.udid = udid
        self.source = source
        self.clock = clock
        self.now = now
    }

    public func run() async {
        async let samples: Void = every { await self.loadSamples() }
        async let picture: Void = every { await self.loadPicture() }
        _ = await (samples, picture)
    }

    private func every(_ load: () async -> Void) async {
        while !Task.isCancelled {
            await load()
            do { try await clock.sleep(for: Self.interval) } catch { return }
        }
    }

    /// A failed ask keeps what was drawn: the next one tries again.
    private func loadSamples() async {
        guard let source = source(), let next = try? await source.slotSimulatorSamples(udid: udid), !Task.isCancelled else { return }
        if samples != next { samples = next }
    }

    private func loadPicture() async {
        // Its age counts from the ask: the answer may be slow.
        let asked = now()
        let shot = try? await source()?.slotSimulatorScreenshot(udid: udid)
        guard !Task.isCancelled else { return }
        picture = shot.map { Picture(jpeg: $0.jpeg, takenAt: asked) }
        foregroundBundleID = shot?.foregroundBundleID
    }
}
