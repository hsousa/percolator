import Foundation

/// One display of a foldable device that has a framebuffer. Cover = screen 1 (the main screen, 1398x2034 on the Duo),
/// inner = screen 3 (2007x2853).
public struct FoldScreen: Sendable, Equatable {
    public var id: UInt32
    public var width: Int
    public var height: Int
    /// The cover screen (lowest screen id; the Duo's two screens both report display class 0): touches target 0. Any other screen is targeted by `TouchTarget`.
    public var isMain: Bool

    public init(id: UInt32, width: Int, height: Int, isMain: Bool) {
        self.id = id; self.width = width; self.height = height; self.isMain = isMain
    }
}

public enum ScreenID {
    /// A display's raw `displayID` as a screen id: non-negative and within UInt32, else nil (never traps).
    public static func validated(_ raw: Int?) -> UInt32? {
        raw.flatMap { UInt32(exactly: $0) }
    }
}

public enum ScreenOrientation {
    /// UIKit interface orientation of a screen (1 portrait, 2 upside down, 3 and 4 landscape) -> the clockwise turn its
    /// content is drawn with (0, 180, 90, 270 degrees). Unknown values -> nil.
    public static func deviceOrientation(uiOrientation: Int) -> DeviceOrientation? {
        switch uiOrientation {
        case 1: .portrait
        case 2: .portraitUpsideDown
        case 3: .landscapeRight
        case 4: .landscapeLeft
        default: nil
        }
    }
}

public enum TouchTarget {
    /// The digitizer target is the plain screen id for every screen but the main one (0). The guest's `dtuhidd` decodes
    /// it into a `DigitizerTarget` and refuses anything else (`0x40000000 | id` fails with "invalid UInt value", which
    /// dropped every touch on the unfolded inner screen); verified live on a Duo with id 3.
    public static func value(for screen: FoldScreen?) -> UInt64 {
        guard let screen, !screen.isMain else { return 0 }
        return UInt64(screen.id)
    }
}

public enum PixelSampling {
    public static let gridSize = 8

    /// Mean of (B + G + R) / 3 over a gridSize x gridSize grid of BGRA pixels (0...255); nil for zero size, a stride
    /// below width x 4, or a buffer shorter than bytesPerRow x height.
    public static func meanBrightness(_ bytes: UnsafeRawBufferPointer, width: Int, height: Int, bytesPerRow: Int) -> Double? {
        guard width > 0, height > 0, bytesPerRow >= width * 4 else { return nil }
        let (needed, overflow) = bytesPerRow.multipliedReportingOverflow(by: height)
        guard !overflow, bytes.count >= needed else { return nil }
        var total = 0.0
        for row in 0..<gridSize {
            let y = (2 * row + 1) * height / (2 * gridSize)
            for column in 0..<gridSize {
                let x = (2 * column + 1) * width / (2 * gridSize)
                let offset = y * bytesPerRow + x * 4
                total += Double(Int(bytes[offset]) + Int(bytes[offset + 1]) + Int(bytes[offset + 2])) / 3
            }
        }
        return total / Double(gridSize * gridSize)
    }
}

public enum LitScreen {
    /// Below this mean brightness (0...255) a screen counts as black.
    public static let blackThreshold = 2.0

    /// The brightest screen with a finite reading. Every reading black: `previous` when it is still among the
    /// readings, else the first main screen, else the first reading. No usable reading: nil.
    public static func pick(_ readings: [(screen: FoldScreen, brightness: Double)], previous: FoldScreen?) -> FoldScreen? {
        let usable = readings.filter { $0.brightness.isFinite }
        guard let brightest = usable.max(by: { $0.brightness < $1.brightness }) else { return nil }
        if brightest.brightness >= blackThreshold { return brightest.screen }
        if let previous, usable.contains(where: { $0.screen.id == previous.id }) { return previous }
        return usable.first(where: { $0.screen.isMain })?.screen ?? usable.first?.screen
    }
}

public enum FoldPolicy {
    /// SpringBoard swaps to the inner screen past about this angle while opening, and back below `closeThreshold`.
    public static let openThreshold = 85.0
    public static let closeThreshold = 20.0

    /// Which screen should be lit once the hinge rests at `angle`: true inner, false cover, nil = in between (unchanged).
    public static func expectsInner(angle: Double) -> Bool? {
        if angle > openThreshold { return true }
        if angle < closeThreshold { return false }
        return nil
    }

    /// The hinge before any fold: open when the inner screen is lit, else closed.
    public static func defaultHinge(innerLit: Bool) -> Double { innerLit ? 180 : 0 }
}

/// Which of a foldable's screens is the cover: the lowest screen id (the Duo's `LCD` = 1, inner `LCD-1` = 3). Both report
/// `displayClass` 0, so the class can't tell them apart.
enum CoverScreen {
    static func id(among ids: [UInt32]) -> UInt32? { ids.min() }
}
