import Darwin
import Foundation

/// The live pointer route (#1544): one connection to the guest's UniversalHID feature carrying our two services. Every
/// call runs on one serial queue, in call order.
final class SimPointerSender: PointerSending, @unchecked Sendable {
    private static let deviceType = sel_registerName("deviceType")
    private static let productFamily = sel_registerName("productFamily")

    private let queue = DispatchQueue(label: "percolator-sim-worker.pointer")
    // Confined to `queue`.
    private var link: GuestHIDLink?

    func isAvailable(udid: String, developerDir: String, frameworks: LoadedFrameworks?) -> Bool {
        guard frameworks?.coreSimulator != nil, SimDisplayAPI.resolvesDeviceLookup(), GuestServices.resolves(),
              XPCBridge.shared != nil, let device = try? SimDisplayAPI.device(udid: udid, developerDir: developerDir),
              let type = SimDisplayAPI.object(device, Self.deviceType) else { return false }
        return SimDisplayAPI.object(type, Self.productFamily) as? String == "iPad"
    }

    func open(udid: String, developerDir: String) throws(HIDError) {
        try onQueue { () throws(HIDError) in
            link = nil
            try connect(udid: udid, developerDir: developerDir)
        }
    }

    func send(_ report: PointerReport, udid: String, developerDir: String) throws(HIDError) {
        try onQueue { () throws(HIDError) in
            // The guest rebooted or dtuhidd restarted: the services went with the connection.
            if link?.isBroken != false { try connect(udid: udid, developerDir: developerDir) }
            try link?.transmit(PointerWire.message(report))
        }
    }

    func close() { queue.sync { link = nil } }

    private func connect(udid: String, developerDir: String) throws(HIDError) {
        let device: AnyObject
        do { device = try SimDisplayAPI.device(udid: udid, developerDir: developerDir) } catch { throw .unavailable(error.why) }
        guard SimDisplayAPI.uint64(device, SimDisplayAPI.deviceState) == SimDisplayAPI.booted else { throw .unavailable("device not booted") }
        let fresh = try GuestHIDLink.open(on: device, feature: PointerWire.featureIdentifier)
        try fresh.request(PointerWire.create(PointerWire.trackpad))
        try fresh.request(PointerWire.create(PointerWire.mouse))
        link = fresh
    }

    /// A failure drops the connection, and the pointer with it.
    private func onQueue(_ body: () throws(HIDError) -> Void) throws(HIDError) {
        let result = queue.sync { () -> Result<Void, HIDError> in
            autoreleasepool {
                do throws(HIDError) {
                    try body()
                    return .success(())
                } catch {
                    link = nil
                    return .failure(error)
                }
            }
        }
        try result.get()
    }
}
