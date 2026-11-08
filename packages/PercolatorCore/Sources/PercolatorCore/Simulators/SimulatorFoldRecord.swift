import Foundation

/// What the daemon knows of an attached foldable from its worker's `foldStatus`/`fold`/`rotate` replies (#293) and from
/// `pose` events the worker sends when the pose changes outside Percolator (#350). Dropped
/// with the worker: a new worker reports its own. Kept apart from the device rotation (`SimulatorService.orientations`):
/// the lit screen's picture turn is what clients show, never what a new worker is rotated to.
struct SimulatorFoldRecord: Sendable, Equatable {
    var hinge: Double?
    /// The inner screen is lit (screenshots capture `primary-1`); nil = unknown (the cover's `primary`).
    var innerLit: Bool?
    /// The lit screen's picture turn (clockwise degrees from portrait), shown instead of the device rotation.
    var pictureDegrees: Int?

    /// A `foldStatus`/`fold` result: `angle` (valid hinge), `screen` cover|inner, `degrees` 0/90/180/270. A hostile
    /// value leaves its field unchanged.
    mutating func apply(_ result: [String: String]?) {
        if let hinge = Self.hinge(result?["angle"]) { self.hinge = hinge }
        switch result?["screen"] {
        case "inner": innerLit = true
        case "cover": innerLit = false
        default: break
        }
        if let degrees = Self.degrees(result?["degrees"]) { pictureDegrees = degrees }
    }

    /// A worker `pose` event: same field rules as `apply(_ result:)` (a hostile value leaves its field unchanged).
    mutating func apply(_ event: SimWorkerEvent) {
        if let angle = event.angle, Self.validHinge(angle) { hinge = Self.normalized(angle) }
        switch event.screen {
        case "inner": innerLit = true
        case "cover": innerLit = false
        default: break
        }
        if let degrees = event.degrees, let valid = Self.degrees(String(degrees)) { pictureDegrees = valid }
    }

    /// The simctl screenshot display of the lit screen (verified live on iPhone Duo: `primary` = 1398x2034 cover,
    /// `primary-1` = 2007x2853 inner).
    var screenshotDisplay: String { innerLit == true ? "primary-1" : "primary" }

    static func hinge(_ text: String?) -> Double? {
        text.flatMap { Double($0) }.flatMap { validHinge($0) ? normalized($0) : nil }
    }

    static func degrees(_ text: String?) -> Int? {
        text.flatMap { Int($0) }.flatMap { [0, 90, 180, 270].contains($0) ? $0 : nil }
    }

    static func validHinge(_ angle: Double) -> Bool { angle.isFinite && (0.0...180.0).contains(angle) }

    /// `-0.0` → `0.0`: `%.3f` prints `-0.000`, which the worker refuses ("invalid angle": no sign allowed).
    static func normalized(_ angle: Double) -> Double { angle + 0 }

    /// The worker's `fold` angle argument: plain decimal, never signed or in exponent form.
    static func argument(_ angle: Double) -> String { String(format: "%.3f", normalized(angle)) }
}
