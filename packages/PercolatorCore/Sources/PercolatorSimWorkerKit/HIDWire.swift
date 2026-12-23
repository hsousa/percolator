import Darwin
import Foundation

// Pure wire builders for the live HID transport: no libxpc, no mach calls, testable byte for byte.
// Field names, message kinds and codes: idb `FBSimulatorDTUHIDTransport` + its wire models (MIT, Meta Platforms).
// GSEvent orientation layout: idb `SimulatorApp/GSEvent.h` (MIT) and Baguette `PurpleEventOrientation.swift`
// (Apache-2.0, tddworks); offsets re-checked live on Xcode 27 / iOS 27.0.

/// An XPC value described as plain data. `SimHIDTransport` turns it into an `xpc_object_t` (`XPCBridge.object`).
enum XPCValue: Equatable, Sendable {
    case text(String)
    case flag(Bool)
    case unsigned(UInt64)
    case signed(Int64)
    case real(Double)
    case bytes(Data)
    case list([XPCValue])
    case map([String: XPCValue])
}

/// The guest `dtuhidd` digitizer feature's messages. Each is an envelope naming the feature and the event kind
/// around a kind-specific payload.
enum DigitizerWire {
    static let featureIdentifier = "com.apple.coredevice.feature.remote.hid.digitizer"

    /// HID usage (page, code) of each hardware button: consumer page, menu (home), power (lock), volume increment and
    /// decrement (the usages Xcode's chrome.json lists for `volume-up`/`volume-down`).
    static func usage(_ button: HIDButton) -> (page: UInt64, code: UInt64) {
        switch button {
        case .home: (0x0C, 0x40)
        case .lock: (0x0C, 0x30)
        case .volumeUp: (0x0C, 0xE9)
        case .volumeDown: (0x0C, 0xEA)
        }
    }

    /// The messages one event becomes, in send order: a touch is one; a button press is press then release (the
    /// transport holds between them); an orientation (Purple port, see below) and keys (`KeyboardWire`) are not
    /// digitizer messages.
    static func message(for event: HIDEvent) -> [XPCValue] {
        switch event {
        case let .touch(phase, x, y, _):
            [touch(phase, x: x, y: y)]
        case let .screenTouch(phase, x, y, target):
            [touch(phase, x: x, y: y, target: target)]
        case .button(let button):
            [press(button, down: true), press(button, down: false)]
        case .orientation, .keys:
            []
        }
    }

    /// `x`, `y`: normalised 0…1 in the PORTRAIT frame. The digitizer knows only began (0), moved (1) and ended (2):
    /// `cancel` is sent as ended.
    static func touch(_ phase: TouchPhase, x: Double, y: Double, target: UInt64 = 0) -> XPCValue {
        let stage: UInt64 = switch phase {
        case .down: 0
        case .move: 1
        case .up, .cancel: 2
        }
        let point = XPCValue.map(["x": .real(x), "y": .real(y)])
        return envelope(featureIdentifier, "IndigoDigitizerEvent", ["eventType": .unsigned(stage), "target": .unsigned(target), "edge": .unsigned(0),
                                                 "pointOne": point])
    }

    /// `state` 1 = pressed, 2 = released.
    static func press(_ button: HIDButton, down: Bool) -> XPCValue {
        let (page, code) = usage(button)
        return envelope(featureIdentifier, "IndigoButtonEvent", ["state": .unsigned(down ? 1 : 2), "usageCode": .unsigned(code),
                                              "usagePage": .unsigned(page)])
    }

    /// The envelope every dtuhidd feature message shares (`KeyboardWire` too).
    static func envelope(_ feature: String, _ kind: String, _ payload: [String: XPCValue]) -> XPCValue {
        .map([
            "featureIdentifier": .text(feature),
            "payload": .map(payload),
            "messageType": .text(kind),
            "isBarrier": .flag(false),
        ])
    }
}

/// The GSEvent orientation message the guest's `PurpleWorkspacePort` accepts: a bare mach header (no body
/// descriptors) followed by the event record. Little-endian (arm64 / x86_64 hosts).
enum PurpleOrientationWire {
    /// `msgh_size`: what the kernel copies.
    static let messageSize = 108
    /// Allocation: the record rounded up, trailing bytes zero.
    static let bufferSize = 112
    static let messageID: UInt32 = 0x7B
    /// GSEvent type 50 (device orientation changed) with flag 0x20000.
    static let eventKind: UInt32 = 50 | 0x2_0000
    static let eventKindOffset = 0x18
    /// Length of the event's data: one UInt32.
    static let dataLength: UInt32 = 4
    static let dataLengthOffset = 0x48
    /// The UIDeviceOrientation raw value (`DeviceOrientation.purpleValue`).
    static let orientationOffset = 0x4C

    // mach_msg_header_t field offsets.
    private static let bitsOffset = 0
    private static let sizeOffset = 4
    private static let remotePortOffset = 8
    private static let idOffset = 20

    /// The whole buffer for `orientation`, addressed to `remotePort` (a send right the caller owns; the message
    /// copies it: MACH_MSG_TYPE_COPY_SEND, no reply port, no voucher).
    static func bytes(orientation: UInt32, remotePort: UInt32) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: bufferSize)
        let words: [(Int, UInt32)] = [
            (orientationOffset, orientation),
            (dataLengthOffset, dataLength),
            (eventKindOffset, eventKind),
            (idOffset, messageID),
            (remotePortOffset, remotePort),
            (sizeOffset, UInt32(messageSize)),
            (bitsOffset, UInt32(MACH_MSG_TYPE_COPY_SEND)),
        ]
        for (offset, value) in words {
            for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
        }
        return bytes
    }
}
