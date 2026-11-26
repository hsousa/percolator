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

    @Test func theDefaultTypeIsTheLastIPhoneTheNewestIOSRuntimeSupports() {
        let catalog = Self.catalog([
            Self.runtime("27.10", types: ["id.iPhone 16", "id.iPhone 17", "id.iPad Pro"]),
            Self.runtime("27.2", types: ["id.iPhone 18"]),
            Self.runtime("28.0", available: false, types: ["id.iPhone 18"]),
            Self.runtime("30.0", platform: "tvOS", types: ["id.Apple TV", "id.iPhone 18"]),
        ])
        #expect(SimEnsure.defaultType(in: catalog) == "iPhone 17")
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
