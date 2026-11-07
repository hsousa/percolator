import Foundation

/// The hinge as a vendor-defined HID event to the guest dtuhidd (`DigitizerWire.envelope` around an
/// `IndigoVendorDefinedEvent`). Pure: bytes pinned in `HingeWireTests` against an event captured from a real Duo.
///
/// Payload `{usagePage 0xFF61, usage 91, version 0, data}`; `data` is a little-endian record: the header
/// `d3 00 00 00 | 04 00 00 81`, then `source`, `provider`, `type` string pairs and `value` followed by a double (the
/// angle in degrees). Key element = `[length incl. NUL, 0, 0, 0x08] + utf8 + NUL`, string value element =
/// `[length, 0, 0, 0x09] + utf8`, each zero-padded to a multiple of 4; number element = `3f 00 00 84` + 8 bytes.
enum HingeWire {
    static let featureIdentifier = "com.apple.coredevice.feature.remote.hid.vendordefined"
    static let messageType = "IndigoVendorDefinedEvent"
    static let usagePage: UInt64 = 0xFF61
    static let usage: UInt64 = 91
    static let source = "hinge-slider-control"
    static let provider = "com.apple.Virtualization.VirtualMachines"
    static let type = "range"
    static let header: [UInt8] = [0xD3, 0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x81]
    static let numberHeader: [UInt8] = [0x3F, 0x00, 0x00, 0x84]
    /// `data(angle:)`'s length.
    static let dataLength = 152

    /// `angle` in degrees, written as given (callers validate 0…180 and finiteness).
    static func data(angle: Double) -> [UInt8] {
        var bytes = header
        bytes += element("source", key: true) + element(source, key: false)
        bytes += element("provider", key: true) + element(provider, key: false)
        bytes += element("type", key: true) + element(type, key: false)
        bytes += element("value", key: true) + numberHeader
        var bits = angle.bitPattern
        for _ in 0..<8 {
            bytes.append(UInt8(truncatingIfNeeded: bits))
            bits >>= 8
        }
        return bytes
    }

    static func message(angle: Double) -> XPCValue { envelope(data(angle: angle)) }

    /// A foldable's rotation is not the Purple-port message: the guest's `locationd` takes it as a second vendor event of
    /// the same kind, `source` `orientation-picker-control`, `type` `enum`, `value` the string below (the app then
    /// re-lays out and the screens report the new `uiOrientation`).
    static let orientationSource = "orientation-picker-control"
    static let orientationType = "enum"

    static func orientationValue(_ orientation: DeviceOrientation) -> String {
        switch orientation {
        case .portrait: "portrait"
        case .portraitUpsideDown: "pud"
        case .landscapeLeft: "landscape-left"
        case .landscapeRight: "landscape-right"
        }
    }

    /// Same header and pairs as the hinge; `value` is a string element flagged last (`0x89`).
    static func orientationData(_ orientation: DeviceOrientation) -> [UInt8] {
        var bytes = header
        bytes += element("source", key: true) + element(orientationSource, key: false)
        bytes += element("provider", key: true) + element(provider, key: false)
        bytes += element("type", key: true) + element(orientationType, key: false)
        bytes += element("value", key: true) + element(orientationValue(orientation), key: false, last: true)
        return bytes
    }

    static func orientationMessage(_ orientation: DeviceOrientation) -> XPCValue { envelope(orientationData(orientation)) }

    private static func envelope(_ data: [UInt8]) -> XPCValue {
        DigitizerWire.envelope(featureIdentifier, messageType, [
            "usagePage": .unsigned(usagePage),
            "usage": .unsigned(usage),
            "version": .unsigned(0),
            "data": .bytes(Data(data)),
        ])
    }

    /// `last`: the collection's last object (flag `0x80` on the type byte).
    private static func element(_ text: String, key: Bool, last: Bool = false) -> [UInt8] {
        let utf8 = Array(text.utf8)
        var bytes: [UInt8] = [UInt8(truncatingIfNeeded: key ? utf8.count + 1 : utf8.count), 0, 0, (key ? 0x08 : 0x09) | (last ? 0x80 : 0)]
        bytes += utf8
        if key { bytes.append(0) }
        while bytes.count % 4 != 0 { bytes.append(0) }
        return bytes
    }
}
