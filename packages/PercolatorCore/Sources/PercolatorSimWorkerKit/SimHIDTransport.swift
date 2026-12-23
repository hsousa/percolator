import Darwin
import Foundation
import ObjectiveC
@preconcurrency import XPC

// (mechanism only: guest dtuhidd reached through `-[SimDevice lookup:error:]` + libxpc's simulator bridge, and the
// guest `PurpleWorkspacePort` for orientation). Message contents and byte layouts: `HIDWire.swift` (idb / Baguette),
// `KeyboardWire.swift` (found in the runtime's dtuhidd).

/// The live provider. Probes are static symbol checks (whether the guest service answers is known per send):
/// `rotation` = CoreSimulator + the device lookup (`SimDisplayAPI.resolvesDeviceLookup`) + `lookup:error:`;
/// `hid` = that + libxpc's simulator bridge; `keyboard` = `hid` (default). None needs the framebuffer's display API.
public struct SimHIDTransportProvider: HIDTransportProvider {
    public init() {}

    public func isHIDAvailable(_ frameworks: LoadedFrameworks?) -> Bool {
        isRotationAvailable(frameworks) && XPCBridge.shared != nil
    }

    public func isRotationAvailable(_ frameworks: LoadedFrameworks?) -> Bool {
        frameworks?.coreSimulator != nil && SimDisplayAPI.resolvesDeviceLookup() && GuestServices.resolves()
    }

    public func makeTransport(udid: String, developerDir: String) async throws -> any HIDTransport {
        guard UUID(uuidString: udid) != nil else { throw HIDError.unavailable("invalid udid") }
        guard !developerDir.isEmpty else { throw HIDError.unavailable("no developer directory") }
        return SimHIDTransport(udid: udid, developerDir: developerDir)
    }
}

/// One booted simulator's input. Every CoreSimulator / XPC / mach call runs on one private serial queue (never the
/// cooperative pool), in `submit` order; `HIDTicket.claim` at the head of each block drops what the caller abandoned.
/// A hung CoreSimulator call wedges the queue (later events reply "hid timed out"); the daemon's `SimWorkerClient`
/// terminates the worker after 3 consecutive such replies (`wedgeLimit`) and relaunches it through its crash fuse. A dead or stalled dtuhidd connection is dropped and reopened by the next event.
final class SimHIDTransport: HIDTransport, @unchecked Sendable {
    /// Between a button's press and release.
    static let buttonHold: useconds_t = 50_000

    private let udid: String
    private let developerDir: String
    private let queue = DispatchQueue(label: "percolator-sim-worker.hid")
    // Confined to `queue`.
    private var device: AnyObject?
    private var link: GuestHIDLink?
    private var keyboardLink: GuestHIDLink?

    init(udid: String, developerDir: String) {
        self.udid = udid
        self.developerDir = developerDir
    }

    func submit(_ event: HIDEvent, ticket: HIDTicket, done: @escaping @Sendable (HIDError?) -> Void) {
        queue.async { [self] in
            guard ticket.claim() else { return }
            let failure = autoreleasepool { () -> HIDError? in
                do throws(HIDError) {
                    try perform(event)
                    return nil
                } catch {
                    return error
                }
            }
            done(failure)
        }
    }

    private func perform(_ event: HIDEvent) throws(HIDError) {
        let device = try bootedDevice()
        if case .orientation(let orientation) = event {
            try PurpleOrientationChannel.send(orientation.purpleValue, to: device)
            return
        }
        if case .keys(let strokes) = event {
            try type(strokes, on: device)
            return
        }
        do {
            let link = try openLink(device)
            for (index, message) in DigitizerWire.message(for: event).enumerated() {
                if index > 0 { usleep(Self.buttonHold) }
                try link.transmit(message)
            }
        } catch {
            link = nil
            throw error
        }
    }

    private func openLink(_ device: AnyObject) throws(HIDError) -> GuestHIDLink {
        if let link, !link.isBroken { return link }
        let fresh = try GuestHIDLink.open(on: device, feature: DigitizerWire.featureIdentifier)
        link = fresh
        return fresh
    }

    /// Every press/release on the keyboard feature, in order. A failed send releases what may still be held
    /// (`KeyboardWire.send`; dtuhidd also resets its keyboard when the connection drops) and drops the link.
    private func type(_ strokes: [KeyStroke], on device: AnyObject) throws(HIDError) {
        let actions = KeyboardWire.actions(for: strokes)
        do {
            let link: GuestHIDLink
            if let keyboardLink, !keyboardLink.isBroken {
                link = keyboardLink
            } else {
                link = try GuestHIDLink.open(on: device, feature: KeyboardWire.featureIdentifier)
                keyboardLink = link
            }
            try KeyboardWire.send(actions) { action throws(HIDError) in try link.transmit(KeyboardWire.message(action)) }
        } catch {
            keyboardLink = nil
            throw error
        }
    }

    private func bootedDevice() throws(HIDError) -> AnyObject {
        let found: AnyObject
        if let device {
            found = device
        } else {
            do {
                found = try SimDisplayAPI.device(udid: udid, developerDir: developerDir)
            } catch {
                throw .unavailable(error.why)
            }
            device = found
        }
        guard SimDisplayAPI.uint64(found, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else {
            link = nil
            keyboardLink = nil
            throw .unavailable("device not booted")
        }
        return found
    }
}

/// `-[SimDevice lookup:error:]`: a guest bootstrap name → a send right in this task (the caller owns it).
enum GuestServices {
    static let lookup = sel_registerName("lookup:error:")
    static let purpleWorkspace = "PurpleWorkspacePort"

    /// Declared on SimDevice and returning `I` (mach_port_t), the shape `sendRight` calls it with.
    static func resolves() -> Bool {
        guard let simDevice = NSClassFromString("SimDevice"), let method = class_getInstanceMethod(simDevice, lookup),
              let encoding = method_getTypeEncoding(method) else { return false }
        return encoding.pointee == UInt8(ascii: "I")
    }

    static func sendRight(named name: String, on device: AnyObject) -> Result<mach_port_t, HIDError> {
        guard let objcMsgSend, SimDisplayAPI.responds(device, lookup) else {
            return .failure(.unavailable("SimDevice cannot look up guest services"))
        }
        typealias Lookup = @convention(c) (AnyObject, Selector, NSString, AutoreleasingUnsafeMutablePointer<NSError?>?) -> mach_port_t
        var failure: NSError?
        let port = unsafeBitCast(objcMsgSend, to: Lookup.self)(device, lookup, name as NSString, &failure)
        if port != mach_port_t(MACH_PORT_NULL) { return .success(port) }
        let why = failure.map { "\($0.domain) \($0.code): \($0.localizedDescription)" } ?? "no such service"
        return .failure(.unavailable("\(name) not running (\(why))"))
    }

    /// A code address: immutable, safe to share.
    nonisolated(unsafe) private static let objcMsgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")
}

/// libxpc's host ↔ simulator bridge, looked up by name (RTLD_DEFAULT) so a macOS without it only loses `hid`.
struct XPCBridge: @unchecked Sendable {
    let endpointForPort: @convention(c) (mach_port_t, UInt64, UInt64) -> xpc_object_t?
    let connectionForEndpoint: @convention(c) (xpc_object_t) -> xpc_connection_t?
    let allowSimulatorToHost: @convention(c) (xpc_connection_t) -> Void

    static let shared = XPCBridge()

    private init?() {
        guard let endpoint: @convention(c) (mach_port_t, UInt64, UInt64) -> xpc_object_t? =
                Self.function("xpc_endpoint_create_mach_port_4sim"),
              let connection: @convention(c) (xpc_object_t) -> xpc_connection_t? = Self.function("xpc_connection_create_from_endpoint"),
              let allow: @convention(c) (xpc_connection_t) -> Void = Self.function("xpc_connection_enable_sim2host_4sim")
        else { return nil }
        endpointForPort = endpoint
        connectionForEndpoint = connection
        allowSimulatorToHost = allow
    }

    private static func function<Signature>(_ name: String) -> Signature? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: Signature.self) }
    }

    /// The one place `XPCValue` becomes libxpc objects.
    static func object(_ value: XPCValue) -> xpc_object_t {
        switch value {
        case .text(let text): return xpc_string_create(text)
        case .flag(let flag): return xpc_bool_create(flag)
        case .unsigned(let number): return xpc_uint64_create(number)
        case .signed(let number): return xpc_int64_create(number)
        case .real(let number): return xpc_double_create(number)
        case .bytes(let data): return data.withUnsafeBytes { xpc_data_create($0.baseAddress ?? UnsafeRawPointer(bitPattern: 1)!, data.count) }
        case .list(let entries):
            let array = xpc_array_create(nil, 0)
            for entry in entries { xpc_array_append_value(array, object(entry)) }
            return array
        case .map(let entries):
            let dictionary = xpc_dictionary_create(nil, nil, 0)
            for (key, entry) in entries { xpc_dictionary_set_value(dictionary, key, object(entry)) }
            return dictionary
        }
    }
}

/// One XPC connection to a guest dtuhidd feature (digitizer, keyboard, vendor-defined hinge, the pointer's UniversalHID).
/// dtuhidd never replies to an event, so `transmit` proves only local transmission: a barrier (libxpc handed everything before it to the connection) plus no error event so far.
final class GuestHIDLink: @unchecked Sendable {
    static let barrierWait: DispatchTimeInterval = .seconds(2)

    private let connection: xpc_connection_t
    private let lock = NSLock()
    private var broken = false

    private init(connection: xpc_connection_t) { self.connection = connection }

    deinit { xpc_connection_cancel(connection) }

    var isBroken: Bool { lock.withLock { broken } }

    static func open(on device: AnyObject, feature: String) throws(HIDError) -> GuestHIDLink {
        guard let bridge = XPCBridge.shared else { throw .unavailable("no libxpc simulator bridge") }
        let port = try GuestServices.sendRight(named: feature, on: device).get()
        // Measured live (Xcode 27, mach_port_get_refs): creating (and releasing) the endpoint leaves our send urefs
        // unchanged, the resumed connection adds its own. So the endpoint never consumes the right `lookup:error:`
        // gave us: release ours on every path, success included (touches keep working after it).
        defer { mach_port_deallocate(mach_task_self_, port) }
        guard let endpoint = bridge.endpointForPort(port, 0, 0) else {
            throw .unavailable("dtuhidd refused the host endpoint")
        }
        guard let connection = bridge.connectionForEndpoint(endpoint) else {
            throw .unavailable("dtuhidd refused the host connection")
        }
        let link = GuestHIDLink(connection: connection)
        xpc_connection_set_event_handler(connection) { [weak link] event in
            guard xpc_get_type(event) == XPC_TYPE_ERROR, let link else { return }
            link.lock.withLock { link.broken = true }
        }
        bridge.allowSimulatorToHost(connection)
        xpc_connection_resume(connection)
        return link
    }

    func transmit(_ message: XPCValue) throws(HIDError) {
        xpc_connection_send_message(connection, XPCBridge.object(message))
        let drained = DispatchSemaphore(value: 0)
        xpc_connection_send_barrier(connection) { drained.signal() }
        if drained.wait(timeout: .now() + Self.barrierWait) == .timedOut {
            throw .sendFailed("dtuhidd connection stalled")
        }
        if isBroken { throw .sendFailed("dtuhidd connection interrupted") }
    }

    /// For the UniversalHID requests dtuhidd does answer.
    func request(_ message: XPCValue) throws(HIDError) {
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        xpc_connection_send_message_with_reply(connection, XPCBridge.object(message), DispatchQueue.global()) { reply in
            answer.failure = Self.failure(in: reply)
            done.signal()
        }
        if done.wait(timeout: .now() + Self.barrierWait) == .timedOut { throw .sendFailed("dtuhidd did not answer") }
        if let why = answer.failure { throw .sendFailed(why) }
    }

    /// Why the guest refused; nil for an accepting reply.
    static func failure(in reply: xpc_object_t) -> String? {
        guard xpc_get_type(reply) == XPC_TYPE_DICTIONARY else { return "dtuhidd connection interrupted" }
        guard let refusal = xpc_dictionary_get_dictionary(reply, "errorContainer") else { return nil }
        guard let info = xpc_dictionary_get_dictionary(refusal, "userInfo"),
              let why = xpc_dictionary_get_string(info, "NSLocalizedDescription") else { return "dtuhidd refused the request" }
        return String(cString: why)
    }

    /// Written before the signal, read after the wait.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var why: String?
        var failure: String? {
            get { lock.withLock { why } }
            set { lock.withLock { why = newValue } }
        }
    }
}

/// Orientation: the `PurpleOrientationWire` message to the guest's PurpleWorkspacePort, send-only.
enum PurpleOrientationChannel {
    static let sendTimeoutMs: mach_msg_timeout_t = 2_000

    static func send(_ value: UInt32, to device: AnyObject) throws(HIDError) {
        let port = try GuestServices.sendRight(named: GuestServices.purpleWorkspace, on: device).get()
        // The message carries a copy of the right (COPY_SEND): ours is released whatever happens.
        defer { mach_port_deallocate(mach_task_self_, port) }
        var bytes = PurpleOrientationWire.bytes(orientation: value, remotePort: port)
        let status = bytes.withUnsafeMutableBytes { raw -> kern_return_t in
            guard let header = raw.baseAddress?.bindMemory(to: mach_msg_header_t.self, capacity: 1) else { return KERN_FAILURE }
            return mach_msg(header, MACH_SEND_MSG | MACH_SEND_TIMEOUT, mach_msg_size_t(PurpleOrientationWire.messageSize), 0,
                            mach_port_t(MACH_PORT_NULL), sendTimeoutMs, mach_port_t(MACH_PORT_NULL))
        }
        guard status == KERN_SUCCESS else { throw .sendFailed("orientation mach_msg \(status)") }
    }
}
