import Foundation

/// One HID report for a service of the guest's `universalhidservice`.
struct PointerReport: Equatable, Sendable {
    let service: UInt64
    let bytes: [UInt8]
}

// Pure wire builders for the guest's pointer (#1544): dtuhidd's UniversalHID feature, the one Device Hub drives. Report
// layouts: ipb `docs/protocol.md` (MIT), re-checked live on Xcode 27.3 / iPadOS 27.3. Little-endian.
enum PointerWire {
    static let featureIdentifier = "com.apple.coredevice.feature.remote.universalhidservice"
    /// Our own services (pointer ids are 0x300...0x3FF). dtuhidd's built-in one (0x501) hides the iPad's cursor.
    /// iPadOS takes a wheel's single steps from a mouse only, and a finger scroll from a trackpad only.
    static let trackpad: UInt64 = 0x350
    static let mouse: UInt64 = 0x351

    private static let moveReport: UInt8 = 0x13
    private static let scrollReport: UInt8 = 0x07

    /// `x`, `y`: normalised 0...1 in the DISPLAYED orientation; `buttons`: every button held.
    static func position(x: Double, y: Double, buttons: UInt8, timestamp: UInt64) -> PointerReport {
        PointerReport(service: trackpad, bytes: [moveReport] + fixed(x) + fixed(y) + [buttons, 0] + little(timestamp))
    }

    /// The most one scroll report moves the content.
    static let maxStep = 127

    /// `dx`, `dy`: how far the content moves, in whole points (the report runs against it): iPadOS reads the one-byte
    /// steps, not the exact fields behind them, so a longer scroll takes several reports. nil phase = a wheel's step.
    static func scroll(dx: Int, dy: Int, phase: PointerOp.ScrollPhase?, timestamp: UInt64) -> [PointerReport] {
        var left = (x: -dx, y: -dy), phase = phase, reports: [PointerReport] = []
        repeat {
            let step = (x: max(-maxStep, min(maxStep, left.x)), y: max(-maxStep, min(maxStep, left.y)))
            left = (left.x - step.x, left.y - step.y)
            let flags: UInt8 = switch phase {
            case nil: 0
            case .began: 1
            case .changed: 2
            case .ended: 4
            }
            let whole = [UInt8(bitPattern: Int8(step.x)), UInt8(bitPattern: Int8(step.y))]
            reports.append(PointerReport(service: phase == nil ? mouse : trackpad, bytes: [scrollReport, flags, 0] + whole
                    + fixed(Double(step.x)) + fixed(Double(step.y)) + little(timestamp)))
            if phase == .began { phase = .changed }
        } while left != (0, 0)
        return reports
    }

    static func message(_ report: PointerReport) -> XPCValue {
        request(["send": .map(["_0": .bytes(Data(report.bytes)), "_1": .unsigned(report.service)])])
    }

    /// Creates `service`, gone again with the connection that asked (its held buttons too). Never `removeService`: dtuhidd
    /// breaks the connection on it.
    static func create(_ service: UInt64) -> XPCValue {
        let usage: [String: XPCValue] = ["DeviceUsagePage": .map(["int": .signed(1)]), "DeviceUsage": .map(["int": .signed(2)])]
        let properties: [String: XPCValue] = [
            "_ServiceID": .map(["uint": .unsigned(service)]),
            "Product": .map(["string": .text("Percolator pointer")]),
            "Transport": .map(["string": .text("CoreDevice")]),
            "DeviceTypeHint": .map(["string": .text(service == mouse ? "Mouse" : "Trackpad")]),
            "PrimaryUsagePage": .map(["int": .signed(1)]),
            "PrimaryUsage": .map(["int": .signed(2)]),
            "DeviceUsagePairs": .map(["array": .list([.map(["dictionary": .map(usage)])])]),
            "UniversalControlVirtualService": .map(["bool": .flag(true)]),
            "RouteEventsIgnoringSystemShellPolicy": .map(["bool": .flag(true)]),
        ]
        return request(["createService": .map(["_0": .map(["_CoreDevice_codablePropertyStorage": .map(properties)])])])
    }

    private static func request(_ payload: [String: XPCValue]) -> XPCValue {
        DigitizerWire.envelope(featureIdentifier, "Request", payload)
    }

    /// Signed 16.16.
    private static func fixed(_ value: Double) -> [UInt8] { little(Int32((value * 65_536).rounded())) }
    private static func little(_ value: some FixedWidthInteger) -> [UInt8] { withUnsafeBytes(of: value.littleEndian) { Array($0) } }
}
