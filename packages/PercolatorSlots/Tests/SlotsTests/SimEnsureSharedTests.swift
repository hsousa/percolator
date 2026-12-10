import Foundation
import Testing
@testable import Slots

/// The pieces `xcslot sim ensure` and the daemon's `simulator.ensure` share (#1017).
@Suite(.timeLimit(.minutes(1))) struct SimEnsureSharedTests {
    private static func runtime(_ version: String, platform: String = "iOS", available: Bool = true, types: [String]) -> SimCatalog.Runtime {
        SimCatalog.Runtime(
            identifier: "\(platform)-\(version)", name: "\(platform) \(version)", version: version, platform: platform,
            isAvailable: available, supportedDeviceTypes: types)
    }

    private static func catalog(_ runtimes: [SimCatalog.Runtime]) -> SimCatalog {
        let types = ["iPhone 16", "iPhone 17", "iPhone 18", "iPad Pro", "Apple TV"].map {
            SimCatalog.DeviceType(name: $0, identifier: "id.\($0)")
        }
        return SimCatalog(devices: [], deviceTypes: types, runtimes: runtimes)
    }

    @Test func theDefaultTypeIsTheHighestIPhoneTheNewestIOSRuntimeSupports() {
        let catalog = Self.catalog([
            Self.runtime("27.10", types: ["id.iPhone 16", "id.iPhone 17", "id.iPad Pro"]),
            Self.runtime("27.2", types: ["id.iPhone 18"]),
            Self.runtime("28.0", available: false, types: ["id.iPhone 18"]),
            Self.runtime("30.0", platform: "tvOS", types: ["id.Apple TV", "id.iPhone 18"]),
        ])
        #expect(SimEnsure.defaultType(in: catalog) == "iPhone 17")
    }

    /// #1348: today's Xcode lists types newest first, and a foldable-only runtime is the newest iOS one.
    @Test func theDefaultTypeIsTheNewestIPhoneProOnTheNewestGeneralRuntime() {
        let names = ["iPhone 18 Pro", "iPhone 18 Pro Max", "iPhone Duo", "iPhone 17 Pro", "iPhone 17e", "iPhone Air", "iPhone 17", "iPhone 11"]
        let types = names.map { SimCatalog.DeviceType(name: $0, identifier: "id.\($0)") }
        let general = Self.runtime("27.0", types: names.filter { $0 != "iPhone Duo" }.map { "id.\($0)" })
        let foldable = Self.runtime("27.1", types: ["id.iPhone Duo"])
        let catalog = SimCatalog(devices: [], deviceTypes: types, runtimes: [general, foldable])
        #expect(SimEnsure.defaultType(in: catalog) == "iPhone 18 Pro")
        // A device runtime listing two unnumbered iPhones decides nothing either.
        let foldables = Self.runtime("27.1", types: ["id.iPhone Duo", "id.iPhone Air"])
        #expect(SimEnsure.defaultType(in: SimCatalog(devices: [], deviceTypes: types, runtimes: [general, foldables])) == "iPhone 18 Pro")
        // Only the foldable runtime: its one iPhone.
        #expect(SimEnsure.defaultType(in: SimCatalog(devices: [], deviceTypes: types, runtimes: [foldable])) == "iPhone Duo")
        // No Pro: the highest model number, its plain one over a variant, whatever the order.
        let plain = Self.runtime("27.0", types: ["id.iPhone 11", "id.iPhone Air", "id.iPhone 17e", "id.iPhone 17"])
        #expect(SimEnsure.defaultType(in: SimCatalog(devices: [], deviceTypes: types, runtimes: [plain])) == "iPhone 17")
    }

    @Test func iPhoneModelNumbers() {
        #expect(SimEnsure.iPhoneModel("iPhone 18 Pro", pro: true) == 18)
        #expect(SimEnsure.iPhoneModel("iPhone 18 Pro Max", pro: true) == nil)
        #expect(SimEnsure.iPhoneModel("iPhone 18 Pro Max", pro: false) == 18)
        #expect(SimEnsure.iPhoneModel("iPhone Air", pro: false) == nil)
        #expect(SimEnsure.iPhoneModel("iPhone SE (3rd generation)", pro: false) == nil)
        #expect(SimEnsure.iPhoneModel("iPad Pro", pro: false) == nil)
    }

    @Test func noIOSRuntimeOrNoIPhoneHasNoDefaultType() {
        #expect(SimEnsure.defaultType(in: Self.catalog([])) == nil)
        #expect(SimEnsure.defaultType(in: Self.catalog([Self.runtime("27.0", types: ["id.iPad Pro"])])) == nil)
    }

    @Test func createArgumentsAndTheCreatedUDID() {
        #expect(SimEnsure.createArguments(name: "ptr-a-iPhone 17", typeID: "T", runtimeID: "R")
            == ["simctl", "create", "ptr-a-iPhone 17", "T", "R"])
        #expect(SimEnsure.createdUDID(Data("ABC-1\n".utf8)) == "ABC-1")
        #expect(SimEnsure.createdUDID(Data()) == nil)
        #expect(SimEnsure.createdUDID(Data("two words\n".utf8)) == nil)
    }

    /// A child being spawned holds a copy of the lock's descriptor until its exec: releasing frees the name all the same.
    @Test func aReleasedEnsureLockIsFreeWhileACopyOfItsDescriptorIsOpen() throws {
        let root = TempRoot()
        let sims = SimRegistry(root: root.url)
        let fd = open(root.url.appending(path: SimEnsure.lockName(for: "n")).path, O_RDWR | O_CREAT, 0o600)
        try #require(fd >= 0)
        try #require(flock(fd, LOCK_EX | LOCK_NB) == 0)
        let copy = dup(fd)
        defer { close(copy) }

        SimRegistry.EnsureLock(fd).release()

        #expect(try sims.tryEnsureLock(name: "n") != nil)
    }

    @Test func aHeldEnsureLockIsRefusedUntilReleased() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sim-lock-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let sims = SimRegistry(root: root)
        let first = try #require(try sims.tryEnsureLock(name: "n"))
        #expect(try sims.tryEnsureLock(name: "n") == nil)
        #expect(try sims.tryEnsureLock(name: "other") != nil)
        first.release()
        #expect(try sims.tryEnsureLock(name: "n") != nil)
    }
}
