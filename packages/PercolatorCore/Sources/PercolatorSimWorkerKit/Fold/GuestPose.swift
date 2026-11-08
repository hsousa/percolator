import Foundation

/// The guest's per-screen device orientation (its "MagicPose"): what Device Hub turns the canvas by. A screen whose
/// content cannot turn (the closed cover's portrait-only home screen) keeps its own `uiOrientation`, so this is the only
/// place the turn shows. nil = the guest says "ambiguous" for that screen.
public struct GuestPose: Sendable, Equatable {
    public var cover: DeviceOrientation?
    public var inner: DeviceOrientation?
    /// The line's own `deviceOrientation:` (the device as a whole). The only field a plain phone could log.
    public var main: DeviceOrientation?

    public init(cover: DeviceOrientation?, inner: DeviceOrientation?, main: DeviceOrientation? = nil) {
        self.cover = cover; self.inner = inner; self.main = main
    }
}

/// Parses the guest log line `locationd` prints for every pose it hands to SpringBoard (verified live on a Duo, iOS 27.1,
/// not redacted):
/// `Sending MagicPose event to client: CMMagicPoseEvent deviceOrientation:Portrait deviceOrientation0:LandscapeLeft
/// deviceOrientation1:Ambiguous hingeState:Closed …` (`…0` = cover, `…1` = inner).
enum GuestPoseLog {
    static let marker = "Sending MagicPose event"
    /// `log show` predicate selecting those lines.
    static let predicate = "eventMessage CONTAINS \"\(marker)\""

    /// The pose on the newest matching line of `output` (log output is chronological), nil when no line matches.
    static func latest(in output: String) -> GuestPose? {
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            if let pose = parse(String(line)) { return pose }
        }
        return nil
    }

    static func parse(_ line: String) -> GuestPose? {
        guard line.contains(marker),
              line.contains("deviceOrientation0:") || line.contains("deviceOrientation1:") || line.contains("deviceOrientation:")
        else { return nil }
        return GuestPose(cover: orientation(after: "deviceOrientation0:", in: line),
                         inner: orientation(after: "deviceOrientation1:", in: line),
                         main: orientation(after: "deviceOrientation:", in: line))
    }

    private static func orientation(after key: String, in line: String) -> DeviceOrientation? {
        guard let range = line.range(of: key) else { return nil }
        let name = line[range.upperBound...].prefix { !$0.isWhitespace }
        switch name {
        case "Portrait": return .portrait
        case "PortraitUpsideDown": return .portraitUpsideDown
        case "LandscapeLeft": return .landscapeLeft
        case "LandscapeRight": return .landscapeRight
        default: return nil
        }
    }
}

/// Where the worker gets the guest's pose from (a seam: tests script it).
public protocol GuestPoseReading: Sendable {
    /// The newest pose the guest logged; nil when none was found or the read failed (callers keep what they had).
    func latest() async -> GuestPose?
}

/// Reads the pose from the guest's unified log: `xcrun simctl spawn <udid> log show --last <window> …`, one short child
/// per read (~0.8 s). The first read looks back far enough to find a pose logged before the worker started; later ones
/// only need to cover the gap since the previous read.
public final class GuestLogPoseReader: GuestPoseReading, @unchecked Sendable {
    static let xcrun = "/usr/bin/xcrun"
    static let initialWindow = "10m"
    static let followWindow = "20s"
    static let timeout: Duration = .seconds(10)

    private let udid: String
    private let runner: any CommandRunning
    private let lock = NSLock()
    private var seeded = false

    public init(udid: String, runner: any CommandRunning) {
        self.udid = udid; self.runner = runner
    }

    static func arguments(udid: String, window: String) -> [String] {
        ["simctl", "spawn", udid, "log", "show", "--last", window, "--style", "compact", "--predicate", GuestPoseLog.predicate]
    }

    public func latest() async -> GuestPose? {
        guard UUID(uuidString: udid) != nil else { return nil }
        let window = lock.withLock { seeded ? Self.followWindow : Self.initialWindow }
        guard let result = try? await runner.run(Self.xcrun, Self.arguments(udid: udid, window: window), timeout: Self.timeout),
              result.status == 0 else { return nil }
        lock.withLock { seeded = true }
        return GuestPoseLog.latest(in: result.stdout)
    }
}
