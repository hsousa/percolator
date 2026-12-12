import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private let feature = "com.apple.coredevice.feature.remote.hid.digitizer"

private func envelope(_ kind: String, _ payload: [String: XPCValue]) -> XPCValue {
    .map(["messageType": .text(kind), "isBarrier": .flag(false), "featureIdentifier": .text(feature), "payload": .map(payload)])
}

private func digitizer(_ type: UInt64, x: Double, y: Double) -> XPCValue {
    envelope("IndigoDigitizerEvent", [
        "pointOne": .map(["x": .real(x), "y": .real(y)]),
        "eventType": .unsigned(type), "edge": .unsigned(0), "target": .unsigned(0),
    ])
}

private func button(page: UInt64, code: UInt64, state: UInt64) -> XPCValue {
    envelope("IndigoButtonEvent", ["usagePage": .unsigned(page), "usageCode": .unsigned(code), "state": .unsigned(state)])
}

@Suite(.timeLimit(.minutes(1))) struct DigitizerWireTests {
    @Test(arguments: [(TouchPhase.down, UInt64(0)), (.move, 1), (.up, 2), (.cancel, 2)])
    func touchMessage(phase: TouchPhase, type: UInt64) {
        #expect(DigitizerWire.message(for: .touch(phase, x: 0.25, y: 0.625, pointer: 0)) == [digitizer(type, x: 0.25, y: 0.625)])
    }

    @Test func homePressIsDownThenUpOnTheConsumerMenuUsage() {
        #expect(DigitizerWire.message(for: .button(.home)) == [
            button(page: 0x0C, code: 0x40, state: 1), button(page: 0x0C, code: 0x40, state: 2),
        ])
    }

    @Test func lockPressIsDownThenUpOnTheConsumerPowerUsage() {
        #expect(DigitizerWire.message(for: .button(.lock)) == [
            button(page: 0x0C, code: 0x30, state: 1), button(page: 0x0C, code: 0x30, state: 2),
        ])
    }

    /// Volume keys (#1371): consumer page, the usages Xcode's own chrome.json lists for `volume-up`/`volume-down`.
    @Test func volumePressesAreDownThenUpOnTheConsumerVolumeUsages() {
        #expect(DigitizerWire.message(for: .button(.volumeUp)) == [
            button(page: 0x0C, code: 0xE9, state: 1), button(page: 0x0C, code: 0xE9, state: 2),
        ])
        #expect(DigitizerWire.message(for: .button(.volumeDown)) == [
            button(page: 0x0C, code: 0xEA, state: 1), button(page: 0x0C, code: 0xEA, state: 2),
        ])
    }

    @Test func orientationIsNotADigitizerMessage() {
        #expect(DigitizerWire.message(for: .orientation(.landscapeLeft)).isEmpty)
    }
}

/// Displayed (0.25, 0.375) through the worker in each orientation, then onto the wire. Binary-exact values.
@Suite(.timeLimit(.minutes(1))) struct DigitizerOrientationWireTests {
    @Test(arguments: [
        (DeviceOrientation.portrait, 0.25, 0.375),
        (.landscapeRight, 0.375, 0.75),
        (.portraitUpsideDown, 0.75, 0.625),
        (.landscapeLeft, 0.625, 0.25),
    ])
    func phasesInEachOrientation(orientation: DeviceOrientation, wireX: Double, wireY: Double) async {
        let transport = FakeTransport()
        let ops = WorkerOpTable(developerDir: "/dev", loader: { nil }).withHID(FakeHIDProvider(transport: transport))
        let set = await ops.handle(WorkerRequest(id: 1, op: "orientationSet", udid: hidUDID, args: ["value": orientation.rawValue]))
        #expect(set.ok, "\(set.message ?? "")")
        for (id, phase) in ["down", "move", "up"].enumerated() {
            let reply = await ops.handle(WorkerRequest(id: 2 + id, op: "touch", udid: hidUDID,
                                                       args: ["phase": phase, "x": "0.25", "y": "0.375"]))
            #expect(reply.ok)
        }
        let wire = transport.events.dropFirst().flatMap(DigitizerWire.message(for:))
        #expect(wire == [digitizer(0, x: wireX, y: wireY), digitizer(1, x: wireX, y: wireY), digitizer(2, x: wireX, y: wireY)])
    }
}

@Suite(.timeLimit(.minutes(1))) struct PurpleOrientationWireTests {
    private func word(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[offset + $1]) << (8 * $1) }
    }

    @Test func layout() {
        let bytes = PurpleOrientationWire.bytes(orientation: 4, remotePort: 0x1234)
        #expect(PurpleOrientationWire.messageSize == 108)
        #expect(bytes.count == 112)
        #expect(word(bytes, 0) == UInt32(MACH_MSG_TYPE_COPY_SEND)) // msgh_bits: remote disposition only
        #expect(word(bytes, 4) == 108) // msgh_size
        #expect(word(bytes, 8) == 0x1234) // msgh_remote_port
        #expect(word(bytes, 12) == 0) // msgh_local_port
        #expect(word(bytes, 16) == 0) // msgh_voucher_port
        #expect(word(bytes, 20) == 0x7B) // msgh_id
        #expect(Array(bytes[0x18..<0x1C]) == [0x32, 0x00, 0x02, 0x00]) // 50 | 0x20000
        #expect(word(bytes, 0x48) == 4)
        #expect(word(bytes, 0x4C) == 4)
        let named: Set<Int> = Set([0, 4, 8, 20, 0x18, 0x48, 0x4C].flatMap { $0..<($0 + 4) })
        #expect(bytes.indices.filter { !named.contains($0) }.allSatisfy { bytes[$0] == 0 })
    }

    @Test(arguments: DeviceOrientation.allCases)
    func orientationWord(orientation: DeviceOrientation) {
        let bytes = PurpleOrientationWire.bytes(orientation: orientation.purpleValue, remotePort: 7)
        #expect(Array(bytes[0x4C..<0x50]) == [UInt8(orientation.purpleValue), 0, 0, 0])
    }
}
