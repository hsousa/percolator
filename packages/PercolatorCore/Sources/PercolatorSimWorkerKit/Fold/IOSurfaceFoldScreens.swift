import Foundation
import IOSurface

/// Reads a booted foldable's displays through CoreSimulator (same device lookup as `IOSurfaceFrameSource`). All calls run
/// on one private serial queue; every method blocks, so callers use `FoldBlocking`.
public final class IOSurfaceFoldScreens: FoldScreenProviding, @unchecked Sendable {
    struct Unreadable: Error { let why: String }

    private let udid: String
    private let developerDir: LazyString
    private let queue = DispatchQueue(label: "percolator-sim-worker.fold")
    private var device: AnyObject?
    /// The displays of the last `screens()` look (queue-confined): `brightness`/`orientation` of that look reuse them
    /// instead of enumerating the ports again per screen.
    private var lastLook: [Entry] = []

    typealias Entry = (screen: FoldScreen, descriptor: AnyObject, state: AnyObject)

    /// Test seam: replaces the live enumeration.
    private let enumerate: (() throws -> [Entry])?

    public convenience init(udid: String, developerDir: @escaping @Sendable () -> String = DeveloperDirectory.shared) {
        self.init(udid: udid, developerDir: developerDir, enumerate: nil)
    }

    init(udid: String, developerDir: @escaping @Sendable () -> String = DeveloperDirectory.shared,
         enumerate: (() throws -> [Entry])?) {
        self.udid = udid
        self.developerDir = LazyString(developerDir)
        self.enumerate = enumerate
    }

    public func isAvailable(_ frameworks: LoadedFrameworks?) -> Bool {
        frameworks?.coreSimulator != nil && SimDisplayAPI.resolvesScreens()
    }

    public func screens() throws -> [FoldScreen] {
        try queue.sync {
            try lookAgain()
            return lastLook.map(\.screen)
        }
    }

    public func brightness(of screen: FoldScreen) throws -> Double {
        try queue.sync {
            guard let entry = try entry(for: screen),
                  let object = SimDisplayAPI.object(entry.descriptor, SimDisplayAPI.framebufferSurface),
                  CFGetTypeID(object) == IOSurfaceGetTypeID() else { throw Unreadable(why: "no framebuffer for screen \(screen.id)") }
            let surface = unsafeDowncast(object, to: IOSurface.self)
            guard IOSurfaceGetPixelFormat(surface) == SimDisplayAPI.bgra,
                  IOSurfaceLock(surface, .readOnly, nil) == kIOReturnSuccess else { throw Unreadable(why: "surface not readable") }
            defer { IOSurfaceUnlock(surface, .readOnly, nil) }
            let bytes = UnsafeRawBufferPointer(start: IOSurfaceGetBaseAddress(surface), count: IOSurfaceGetAllocSize(surface))
            guard let mean = PixelSampling.meanBrightness(bytes, width: IOSurfaceGetWidth(surface), height: IOSurfaceGetHeight(surface),
                                                          bytesPerRow: IOSurfaceGetBytesPerRow(surface)) else {
                throw Unreadable(why: "surface geometry")
            }
            return mean
        }
    }

    public func orientation(of screen: FoldScreen) -> DeviceOrientation? {
        queue.sync {
            guard let entry = try? entry(for: screen), let raw = SimDisplayAPI.uiOrientation(of: entry.descriptor)
            else { return nil }
            return ScreenOrientation.deviceOrientation(uiOrientation: raw)
        }
    }

    /// Queue-confined. From the last look when it has the screen, else a fresh enumeration.
    private func entry(for screen: FoldScreen) throws -> Entry? {
        if let found = lastLook.first(where: { $0.screen.id == screen.id }) { return found }
        try lookAgain()
        return lastLook.first(where: { $0.screen.id == screen.id })
    }

    /// Queue-confined. A failed enumeration (device gone, rebooting) clears the look: nothing stale is served after it.
    private func lookAgain() throws {
        do {
            lastLook = try enumerate?() ?? entries()
        } catch {
            lastLook = []
            throw error
        }
    }

    /// Queue-confined. Displays with a live framebuffer surface; the lowest-id one (the Duo's cover) is `isMain`.
    private func entries() throws -> [Entry] {
        let device = try self.device ?? SimDisplayAPI.device(udid: udid, developerDir: developerDir.value)
        self.device = device
        guard SimDisplayAPI.uint64(device, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else { throw Unreadable(why: "device not booted") }
        let found = SimDisplayAPI.renderableDisplays(device).compactMap { entry -> (id: UInt32, width: Int, height: Int, descriptor: AnyObject, state: AnyObject)? in
            guard let id = ScreenID.validated(SimDisplayAPI.screenID(of: entry.descriptor)),
                  let object = SimDisplayAPI.object(entry.descriptor, SimDisplayAPI.framebufferSurface),
                  CFGetTypeID(object) == IOSurfaceGetTypeID() else { return nil }
            let surface = unsafeDowncast(object, to: IOSurface.self)
            return (id, IOSurfaceGetWidth(surface), IOSurfaceGetHeight(surface), entry.descriptor, entry.state)
        }
        // Both Duo screens report `displayClass` 0 (verified live), so the class can't tell the cover from the inner
        // screen: the cover (`LCD`, id 1) is the display with the lowest screen id, the inner (`LCD-1`, id 3) the other.
        let cover = CoverScreen.id(among: found.map(\.id))
        return found.map { screen in
            (FoldScreen(id: screen.id, width: screen.width, height: screen.height, isMain: screen.id == cover),
             screen.descriptor, screen.state)
        }
    }
}
