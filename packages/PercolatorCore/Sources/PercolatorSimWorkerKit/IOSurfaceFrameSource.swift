import Foundation
import IOSurface
import ObjectiveC

/// The CoreSimulator classes, protocols and selectors the live frame source drives (found by runtime introspection on
/// Xcode 27 / iOS 27, see AGENTS.md). All live in CoreSimulator (its CoreSimDeviceIO sub-framework); SimulatorKit is
/// not needed.
enum SimDisplayAPI {
    static let serviceContext = "SimServiceContext"
    static let sharedContext = sel_registerName("sharedServiceContextForDeveloperDir:error:")
    static let defaultDeviceSet = sel_registerName("defaultDeviceSetWithError:")
    static let devicesByUDID = sel_registerName("devicesByUDID")
    static let io = sel_registerName("io")
    /// `SimDevice.state` (unsigned long long): 3 = booted.
    static let deviceState = sel_registerName("state")
    static let booted: UInt64 = 3
    static let ioPorts = sel_registerName("ioPorts")
    static let descriptor = sel_registerName("descriptor")
    static let state = sel_registerName("state")
    static let displayClass = sel_registerName("displayClass")
    static let framebufferSurface = sel_registerName("framebufferSurface")
    static let registerSurfaces = sel_registerName("registerCallbackWithUUID:ioSurfacesChangeCallback:")
    static let unregisterSurfaces = sel_registerName("unregisterIOSurfacesChangeCallbackWithUUID:")
    static let registerDamage = sel_registerName("registerCallbackWithUUID:damageRectanglesCallback:")
    static let unregisterDamage = sel_registerName("unregisterDamageRectanglesCallbackWithUUID:")
    static let surfaceRenderable = "SimDisplayIOSurfaceRenderable"
    static let renderable = "SimDisplayRenderable"
    static let descriptorState = "SimDisplayDescriptorState"
    /// `displayClass` of the device's main screen (others: external/CarPlay displays).
    static let mainDisplayClass: UInt16 = 0
    /// 'BGRA'.
    static let bgra: OSType = 0x4247_5241

    /// True when every class, protocol and selector above resolves in the loaded runtime.
    static func resolves() -> Bool {
        guard resolvesDeviceLookup(),
              let device = NSClassFromString("SimDevice"), class_getInstanceMethod(device, io) != nil,
              let client = NSClassFromString("SimDeviceIOClient"), class_getInstanceMethod(client, ioPorts) != nil
        else { return false }
        return declares(surfaceRenderable, [framebufferSurface, registerSurfaces, unregisterSurfaces])
            && declares(renderable, [registerDamage, unregisterDamage])
            && declares(descriptorState, [displayClass])
            && returnType(descriptorState, displayClass) == "S"
            && declares("SimDeviceIOPortInterface", [descriptor])
    }

    /// Just what `device(udid:developerDir:)` and the booted check need (no display API): service context, device
    /// set, `SimDevice.state` returning Q.
    static func resolvesDeviceLookup() -> Bool {
        guard let context = NSClassFromString(serviceContext), class_getClassMethod(context, sharedContext) != nil,
              class_getInstanceMethod(context, defaultDeviceSet) != nil,
              let set = NSClassFromString("SimDeviceSet"), class_getInstanceMethod(set, devicesByUDID) != nil,
              let device = NSClassFromString("SimDevice"),
              let stateMethod = class_getInstanceMethod(device, deviceState)
        else { return false }
        // The scalar returns are called through a cast objc_msgSend: their encodings must match the cast.
        return method_getTypeEncoding(stateMethod).map { String(cString: $0).hasPrefix("Q") } == true
    }

    struct LookupError: Error { let why: String }

    /// The `SimDevice` for `udid` in the default device set (blocking XPC: call off the cooperative pool).
    static func device(udid: String, developerDir: String) throws(LookupError) -> AnyObject {
        guard let contextClass = NSClassFromString(serviceContext),
              let context = object(contextClass as AnyObject, sharedContext, developerDir as NSString)
        else { throw LookupError(why: "no CoreSimulator service context") }
        guard let set = objectNoError(context, defaultDeviceSet),
              let devices = object(set, devicesByUDID) as? NSDictionary,
              let uuid = NSUUID(uuidString: udid), let device = devices[uuid]
        else { throw LookupError(why: "no device \(udid)") }
        return device as AnyObject
    }

    private static func returnType(_ name: String, _ selector: Selector) -> Character? {
        guard let proto = objc_getProtocol(name),
              let types = protocol_getMethodDescription(proto, selector, true, true).types else { return nil }
        return String(cString: types).first
    }

    private static func declares(_ name: String, _ selectors: [Selector]) -> Bool {
        guard let proto = objc_getProtocol(name) else { return false }
        return selectors.allSatisfy { protocol_getMethodDescription(proto, $0, true, true).name != nil }
    }

    // objc_msgSend, cast per call shape. RTLD_DEFAULT = -2 on Darwin.
    /// Immutable after init (a code address), so sharing it across threads is safe.
    nonisolated(unsafe) private static let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend")

    private typealias ObjectFn = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
    private typealias ObjectArgErrorFn = @convention(c) (AnyObject, Selector, AnyObject, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
    private typealias ObjectErrorFn = @convention(c) (AnyObject, Selector, UnsafeMutableRawPointer?) -> Unmanaged<AnyObject>?
    private typealias UInt16Fn = @convention(c) (AnyObject, Selector) -> UInt16
    private typealias UInt64Fn = @convention(c) (AnyObject, Selector) -> UInt64
    private typealias VoidArgFn = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias VoidArgArgFn = @convention(c) (AnyObject, Selector, AnyObject, AnyObject) -> Void

    static func object(_ receiver: AnyObject, _ selector: Selector) -> AnyObject? {
        guard let msgSend, responds(receiver, selector) else { return nil }
        return unsafeBitCast(msgSend, to: ObjectFn.self)(receiver, selector)?.takeUnretainedValue()
    }

    static func object(_ receiver: AnyObject, _ selector: Selector, _ arg: AnyObject) -> AnyObject? {
        guard let msgSend, responds(receiver, selector) else { return nil }
        return unsafeBitCast(msgSend, to: ObjectArgErrorFn.self)(receiver, selector, arg, nil)?.takeUnretainedValue()
    }

    static func objectNoError(_ receiver: AnyObject, _ selector: Selector) -> AnyObject? {
        guard let msgSend, responds(receiver, selector) else { return nil }
        return unsafeBitCast(msgSend, to: ObjectErrorFn.self)(receiver, selector, nil)?.takeUnretainedValue()
    }

    static func uint64(_ receiver: AnyObject, _ selector: Selector) -> UInt64? {
        guard let msgSend, responds(receiver, selector) else { return nil }
        return unsafeBitCast(msgSend, to: UInt64Fn.self)(receiver, selector)
    }

    static func uint16(_ receiver: AnyObject, _ selector: Selector) -> UInt16? {
        guard let msgSend, responds(receiver, selector) else { return nil }
        return unsafeBitCast(msgSend, to: UInt16Fn.self)(receiver, selector)
    }

    static func send(_ receiver: AnyObject, _ selector: Selector, _ arg: AnyObject) {
        guard let msgSend else { return }
        unsafeBitCast(msgSend, to: VoidArgFn.self)(receiver, selector, arg)
    }

    static func send(_ receiver: AnyObject, _ selector: Selector, _ arg: AnyObject, _ arg2: AnyObject) {
        guard let msgSend else { return }
        unsafeBitCast(msgSend, to: VoidArgArgFn.self)(receiver, selector, arg, arg2)
    }

    static func responds(_ object: AnyObject, _ selector: Selector) -> Bool {
        (object as? NSObjectProtocol)?.responds(to: selector) ?? false
    }

    static func conforms(_ object: AnyObject, _ name: String) -> Bool {
        guard let proto = objc_getProtocol(name) else { return false }
        return (object as? NSObjectProtocol)?.conforms(to: proto) ?? false
    }
}

/// The live provider: probe = CoreSimulator loaded and `SimDisplayAPI.resolves()`.
public struct IOSurfaceFrameSourceProvider: FrameSourceProvider {
    public init() {}

    public func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool {
        guard frameworks?.coreSimulator != nil else { return false }
        return SimDisplayAPI.resolves()
    }

    public func makeSource(udid: String, developerDir: String) async throws -> any FrameSource {
        guard UUID(uuidString: udid) != nil else { throw FrameError.unavailable("invalid udid") }
        guard !developerDir.isEmpty else { throw FrameError.unavailable("no developer directory") }
        return IOSurfaceFrameSource(udid: udid, developerDir: developerDir)
    }
}

/// Reads the main display's IOSurface of one booted simulator through CoreSimulator's device IO ports.
///
/// Every CoreSimulator call runs on one private serial queue (never the cooperative pool: they are blocking XPC). Per
/// `nextFrame` it registers an IOSurface-change and a damage callback under a fresh UUID (they only signal a
/// semaphore, so nothing is buffered), takes `framebufferSurface` (waiting for a callback, up to the deadline, while
/// the display has none yet), locks it read-only (the lock waits for pending GPU writes), copies it into one reused
/// buffer via `FramePacker`, unlocks, and unregisters both callbacks. The caller's wait is bounded by `timeout` and
/// by cancellation independently of the queue (`FrameCaptureQueue`): an abandoned capture finishes (and deregisters)
/// on its own; at most `maxPending` captures (in flight + abandoned) may be outstanding, further calls fail `busy`.
final class IOSurfaceFrameSource: FrameSource, @unchecked Sendable {
    static let maxPending = 2

    private let udid: String
    private let developerDir: String
    private let gate = FrameCaptureQueue(maxPending: IOSurfaceFrameSource.maxPending)
    // Queue-confined.
    private var device: AnyObject?
    private var display: AnyObject?
    private var buffer = Data()

    init(udid: String, developerDir: String) {
        self.udid = udid
        self.developerDir = developerDir
    }

    func nextFrame(timeout: Duration) async throws -> Frame {
        try await gate.nextFrame(timeout: timeout) { [self] deadline in try capture(deadline: deadline) }
    }

    // MARK: Queue-confined

    private func capture(deadline: DispatchTime) throws -> Frame {
        // A capture queued behind an abandoned one may start after its caller gave up.
        if DispatchTime.now() >= deadline { throw FrameError.timedOut }
        let device = try self.device ?? findDevice()
        self.device = device
        guard SimDisplayAPI.uint64(device, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else {
            self.display = nil
            throw FrameError.unavailable("device not booted")
        }
        let display = try self.display ?? findMainDisplay(device)
        self.display = display
        let uuid = NSUUID()
        do {
            return try CallbackCapture.run(
                deadline: deadline,
                register: { block in
                    SimDisplayAPI.send(display, SimDisplayAPI.registerSurfaces, uuid, block)
                    SimDisplayAPI.send(display, SimDisplayAPI.registerDamage, uuid, block)
                },
                unregister: {
                    SimDisplayAPI.send(display, SimDisplayAPI.unregisterSurfaces, uuid)
                    SimDisplayAPI.send(display, SimDisplayAPI.unregisterDamage, uuid)
                },
                poll: {
                    guard let object = SimDisplayAPI.object(display, SimDisplayAPI.framebufferSurface),
                          CFGetTypeID(object) == IOSurfaceGetTypeID() else { return nil }
                    return try copy(unsafeDowncast(object, to: IOSurface.self))
                }
            )
        } catch FrameError.timedOut {
            self.display = nil
            throw FrameError.timedOut
        }
    }

    private func findDevice() throws -> AnyObject {
        do {
            return try SimDisplayAPI.device(udid: udid, developerDir: developerDir)
        } catch {
            throw FrameError.unavailable(error.why)
        }
    }

    private func findMainDisplay(_ device: AnyObject) throws -> AnyObject {
        guard let io = SimDisplayAPI.object(device, SimDisplayAPI.io),
              let ports = SimDisplayAPI.object(io, SimDisplayAPI.ioPorts) as? NSArray
        else { throw FrameError.unavailable("device has no IO client") }
        for port in ports {
            guard let descriptor = SimDisplayAPI.object(port as AnyObject, SimDisplayAPI.descriptor),
                  SimDisplayAPI.conforms(descriptor, SimDisplayAPI.surfaceRenderable),
                  SimDisplayAPI.conforms(descriptor, SimDisplayAPI.renderable),
                  let state = SimDisplayAPI.object(descriptor, SimDisplayAPI.state),
                  SimDisplayAPI.conforms(state, SimDisplayAPI.descriptorState),
                  SimDisplayAPI.uint16(state, SimDisplayAPI.displayClass) == SimDisplayAPI.mainDisplayClass
            else { continue }
            return descriptor
        }
        throw FrameError.unavailable("device has no main display")
    }

    private func copy(_ surface: IOSurfaceRef) throws -> Frame {
        let format = IOSurfaceGetPixelFormat(surface)
        guard format == SimDisplayAPI.bgra, IOSurfaceGetBytesPerElement(surface) == FramePacker.bytesPerPixel else {
            throw FrameError.unsupportedFormat(format)
        }
        // Refuse an oversized surface before copying it (FrameOp would drop the frame anyway).
        let (rawBytes, overflow) = IOSurfaceGetHeight(surface).multipliedReportingOverflow(by: IOSurfaceGetWidth(surface) * FramePacker.bytesPerPixel)
        guard !overflow, rawBytes <= FrameOp.maxRawBytes else { throw FrameError.tooLarge }
        // Without kIOSurfaceLockAvoidSync the lock first waits for outstanding GPU writes to the surface.
        guard IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { throw FrameError.unavailable("surface lock failed") }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let bytes = UnsafeRawBufferPointer(start: IOSurfaceGetBaseAddress(surface), count: IOSurfaceGetAllocSize(surface))
        return try FramePacker.pack(
            width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface),
            bytesPerRow: IOSurfaceGetBytesPerRow(surface), bytes: bytes, into: &buffer
        )
    }
}
