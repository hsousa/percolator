import Foundation
import IOSurface
import ObjectiveC

/// The CoreSimulator classes, protocols and selectors the live frame source drives (found by runtime introspection on
/// Xcode 27 / iOS 27, see docs/internals/sim-worker.md). All live in CoreSimulator (its CoreSimDeviceIO sub-framework); SimulatorKit is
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
    /// On the descriptor (protocol `SimScreen`): `screenProperties` (`SimScreenProperties`: `screenID` I, `uiOrientation` I).
    static let screenProperties = sel_registerName("screenProperties")
    static let screenID = sel_registerName("screenID")
    static let uiOrientation = sel_registerName("uiOrientation")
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

    /// Every display port that is a framebuffer-renderable display: its descriptor and its state.
    static func renderableDisplays(_ device: AnyObject) -> [(descriptor: AnyObject, state: AnyObject)] {
        guard let io = object(device, SimDisplayAPI.io), let ports = object(io, ioPorts) as? NSArray else { return [] }
        return ports.compactMap { port in
            guard let descriptor = object(port as AnyObject, SimDisplayAPI.descriptor),
                  conforms(descriptor, surfaceRenderable), conforms(descriptor, renderable),
                  let state = object(descriptor, SimDisplayAPI.state), conforms(state, descriptorState) else { return nil }
            return (descriptor, state)
        }
    }

    /// The descriptor's `screenProperties` (a `ROCKImmutableProxy` of `SimScreenProperties`, no KVC: scalars through
    /// a cast `objc_msgSend`). `SimScreenProperties.screenID`/`uiOrientation` are `I` (unsigned int).
    private static func screenProperty(_ descriptor: AnyObject, _ selector: Selector) -> Int? {
        // Remote proxies: `responds(to:)` is unreliable, the protocol declarations are checked by `resolvesScreens`.
        guard let msgSend,
              let properties = unsafeBitCast(msgSend, to: ObjectFn.self)(descriptor, screenProperties)?.takeUnretainedValue()
        else { return nil }
        return Int(unsafeBitCast(msgSend, to: UInt32Fn.self)(properties, selector))
    }

    /// The display's screen id (`screenProperties.screenID`: Duo cover 1, inner 3), nil when unreadable.
    static func screenID(of descriptor: AnyObject) -> Int? { screenProperty(descriptor, screenID) }

    /// The display content's UIKit interface orientation (`screenProperties.uiOrientation`), nil when unreadable.
    static func uiOrientation(of descriptor: AnyObject) -> Int? { screenProperty(descriptor, uiOrientation) }

    /// The fold selectors resolve (CoreSimulator present is checked by `resolves`).
    static func resolvesScreens() -> Bool {
        resolves() && declares("SimScreen", [screenProperties]) && declares("SimScreenProperties", [screenID, uiOrientation])
            && returnType("SimScreenProperties", screenID) == "I" && returnType("SimScreenProperties", uiOrientation) == "I"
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
    private typealias UInt32Fn = @convention(c) (AnyObject, Selector) -> UInt32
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
    /// Follows the lit screen of a foldable; nil = always the main-class display.
    public let chooser: (any FrameDisplayChoosing)?

    public init(chooser: (any FrameDisplayChoosing)? = nil) { self.chooser = chooser }

    public func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool {
        guard frameworks?.coreSimulator != nil else { return false }
        return SimDisplayAPI.resolves()
    }

    public func makeSource(udid: String, developerDir: String) async throws -> any FrameSource {
        guard UUID(uuidString: udid) != nil else { throw FrameError.unavailable("invalid udid") }
        guard !developerDir.isEmpty else { throw FrameError.unavailable("no developer directory") }
        return IOSurfaceFrameSource(udid: udid, developerDir: developerDir, chooser: chooser)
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
    private var displayScreenID: UInt32?
    let chooser: (any FrameDisplayChoosing)?
    private var buffer = Data()
    // The one long-lived damage registration (queue-confined except `latch`/`damageState`): re-made when the display
    // changes, dropped by `stopDamage`.
    let latch = DamageLatch()
    private let damageUUID = NSUUID()
    private var damageDisplay: AnyObject?
    private var damageBlock: AnyObject?
    /// Enabled by the ring pump only (`enableDamage`); also holds the chooser's lit-screen observer: a fold fires the
    /// latch, so the pump captures the new screen at once instead of at the next heartbeat (the damage registration
    /// still sits on the old display until that capture moves it).
    private let damageState = DamageState()

    init(udid: String, developerDir: String, chooser: (any FrameDisplayChoosing)? = nil) {
        self.chooser = chooser
        self.udid = udid
        self.developerDir = developerDir
    }

    /// Released while still registered (e.g. a source the pump never ran): unregister on the queue. Nothing queued can
    /// still reference `self` here (queued work retains it), so reading the queue-confined fields is safe.
    deinit {
        let (first, observer) = damageState.stopTakingObserver()
        if let observer { chooser?.removeLitScreenObserver(observer) }
        guard first, let display = damageDisplay else { return }
        nonisolated(unsafe) let registered = display
        let uuid = damageUUID
        gate.enqueue { SimDisplayAPI.send(registered, SimDisplayAPI.unregisterDamage, uuid) }
    }

    func nextFrame(timeout: Duration) async throws -> Frame {
        await chooser?.followLitScreen()
        return try await gate.nextFrame(timeout: timeout) { [self] deadline in try capture(deadline: deadline) }
    }

    var damage: (any DamageSignal)? { damageState.isLive ? latch : nil }

    var wantsDamageRegistration: Bool { damageState.shouldRegister }

    func enableDamage() {
        _ = damageState.enable { chooser?.addLitScreenObserver { [latch] in latch.fire() } }
    }

    func stopDamage() {
        let (first, observer) = damageState.stopTakingObserver()
        if let observer { chooser?.removeLitScreenObserver(observer) }
        guard first else { return }
        gate.enqueue { [self] in
            if let display = damageDisplay { SimDisplayAPI.send(display, SimDisplayAPI.unregisterDamage, damageUUID) }
            damageDisplay = nil
            damageBlock = nil
        }
    }

    // MARK: Queue-confined

    /// Registers the long-lived damage observer on `display` (once per display; a changed display moves it). The block
    /// only fires the latch. Not registered after `stopDamage`. A move also fires the latch once: the new display's
    /// picture (or its first redraws, before the registration existed) gets a capture that no damage event announced.
    private func registerDamage(on display: AnyObject) {
        guard damageState.shouldRegister, damageDisplay !== display else { return }
        let moved = damageDisplay != nil
        if let old = damageDisplay { SimDisplayAPI.send(old, SimDisplayAPI.unregisterDamage, damageUUID) }
        let fire: @convention(block) () -> Void = { [latch] in latch.fire() }
        let block = unsafeBitCast(fire, to: AnyObject.self)
        damageBlock = block
        SimDisplayAPI.send(display, SimDisplayAPI.registerDamage, damageUUID, block)
        damageDisplay = display
        damageState.registered()
        if moved { latch.fire() }
    }

    private func capture(deadline: DispatchTime) throws -> Frame {
        // A capture queued behind an abandoned one may start after its caller gave up.
        if DispatchTime.now() >= deadline { throw FrameError.timedOut }
        let device = try self.device ?? findDevice()
        self.device = device
        guard SimDisplayAPI.uint64(device, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else {
            self.display = nil
            throw FrameError.unavailable("device not booted")
        }
        let wanted = DisplayChoice.screenID(chooser: chooser)
        if DisplayChoice.needsNewDisplay(cached: displayScreenID, wanted: wanted) { self.display = nil }
        let display = try self.display ?? findDisplay(device, screenID: wanted)
        self.display = display
        displayScreenID = wanted
        registerDamage(on: display)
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

    private func findDisplay(_ device: AnyObject, screenID: UInt32?) throws -> AnyObject {
        guard let screenID else { return try findMainDisplay(device) }
        for entry in SimDisplayAPI.renderableDisplays(device)
        where SimDisplayAPI.screenID(of: entry.descriptor) == Int(screenID) {
            return entry.descriptor
        }
        throw FrameError.unavailable("device has no screen \(screenID)")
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
        let clock = ContinuousClock()
        let lockStart = clock.now
        guard IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { throw FrameError.unavailable("surface lock failed") }
        defer { IOSurfaceUnlock(surface, .readOnly, nil) }
        let packStart = clock.now
        let bytes = UnsafeRawBufferPointer(start: IOSurfaceGetBaseAddress(surface), count: IOSurfaceGetAllocSize(surface))
        let frame = try FramePacker.pack(
            width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface),
            bytesPerRow: IOSurfaceGetBytesPerRow(surface), bytes: bytes, into: &buffer
        )
        CaptureTimings.shared.record(lock: RingPumpStats.seconds(packStart - lockStart),
                                     pack: RingPumpStats.seconds(clock.now - packStart))
        return frame
    }
}

/// Which display the frame source captures (pure, so the choice is testable without a device).
enum DisplayChoice {
    static func screenID(chooser: (any FrameDisplayChoosing)?) -> UInt32? { chooser?.litScreenID() }
    static func needsNewDisplay(cached: UInt32?, wanted: UInt32?) -> Bool { cached != wanted }
}

/// The long-lived damage registration's life: enabled (by the pump) → registered (first capture) → stopped (final).
/// Read by the pump's task, written on the queue. Also holds the chooser's lit-screen observer token.
final class DamageState: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var live = false
    private var stopped = false
    private var observer: Int?

    var isLive: Bool { lock.withLock { live && !stopped } }
    /// A capture may register damage: enabled and not stopped (never for a source nobody enabled: the `frame` op's).
    var shouldRegister: Bool { lock.withLock { enabled && !stopped } }
    var isStopped: Bool { lock.withLock { stopped } }
    func registered() { lock.withLock { live = true } }

    /// True the first time, unless already stopped; `observe` runs then (under the lock: a racing `stop` sees its token).
    func enable(observe: () -> Int? = { nil }) -> Bool {
        lock.withLock {
            guard !enabled, !stopped else { return false }
            enabled = true
            observer = observe()
            return true
        }
    }

    /// True the first time.
    func stop() -> Bool { stopTakingObserver().first }

    /// `first` = this call stopped it; `observer` = the token to remove (once).
    func stopTakingObserver() -> (first: Bool, observer: Int?) {
        lock.withLock {
            defer {
                stopped = true
                observer = nil
            }
            return (!stopped, observer)
        }
    }
}
