import Foundation
@testable import Slots
import Testing

/// `SimCatalog` (decoding `simctl list -j`) and `SimEnsure.plan` over fixture JSON: no real `simctl`.
@Suite(.timeLimit(.minutes(1))) struct SimEnsureTests {
    static let iPhone17 = "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
    static let iPhoneDuo = "com.apple.CoreSimulator.SimDeviceType.iPhone-Duo"

    /// The newest iOS runtime (27.1) lacks iPhone 17: the newest one that supports it (27.0) wins, not the newest
    /// overall; tvOS never counts; 28.0 iOS is not available.
    static func catalog(devices: String = "{}") throws -> SimCatalog {
        try SimCatalog.parse(Data("""
        {"devicetypes":[{"name":"iPhone 17","identifier":"\(iPhone17)"},{"name":"iPhone Duo","identifier":"\(iPhoneDuo)"}],
         "runtimes":[
          {"platform":"iOS","isAvailable":true,"version":"26.5","name":"iOS 26.5","identifier":"rt-26-5","supportedDeviceTypes":[{"identifier":"\(iPhone17)"}]},
          {"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27-0","supportedDeviceTypes":[{"identifier":"\(iPhone17)"}]},
          {"platform":"iOS","isAvailable":true,"version":"27.1","name":"iOS 27.1","identifier":"rt-27-1","supportedDeviceTypes":[{"identifier":"\(iPhoneDuo)"}]},
          {"platform":"iOS","isAvailable":false,"version":"28.0","name":"iOS 28.0","identifier":"rt-28-0","supportedDeviceTypes":[{"identifier":"\(iPhone17)"}]},
          {"platform":"tvOS","isAvailable":true,"version":"29.0","name":"tvOS 29.0","identifier":"rt-tv","supportedDeviceTypes":[{"identifier":"\(iPhone17)"}]}
         ],
         "devices":\(devices),
         "pairs":{}}
        """.utf8))
    }

    static func device(_ name: String, _ udid: String, available: Bool = true) -> String {
        #"{"name":"\#(name)","udid":"\#(udid)","isAvailable":\#(available),"state":"Shutdown"}"#
    }

    let here = "/wt/here"

    func plan(
        _ catalog: SimCatalog, name: String = "ptr-4-iPhone", type: String = "iPhone 17", runtime: String? = nil,
        registry: [SimRegistry.Entry] = [], live: Set<String> = []
    ) throws(SimEnsureError) -> SimEnsurePlan {
        try SimEnsure.plan(
            catalog: catalog, name: name, type: type, runtime: runtime, registry: registry, worktree: here,
            isDirectory: { live.contains($0) })
    }

    func entry(_ udid: String, _ worktree: String) -> SimRegistry.Entry {
        SimRegistry.Entry(udid: udid, worktree: worktree, registeredAt: Date(timeIntervalSince1970: 0))
    }

    // MARK: - Catalog

    /// #1030: gone from the runtime list or listed unavailable; the device's own flag and unlisted udids don't count.
    @Test func devicesOnAMissingRuntimeAreFoundByTheirRuntime() throws {
        let catalog = try Self.catalog(devices: """
            {"rt-27-0":[\(Self.device("a", "HERE", available: false))],
             "rt-28-0":[\(Self.device("b", "UNAVAILABLE", available: false))],
             "rt-removed":[\(Self.device("c", "REMOVED", available: false)),\(Self.device("d", "UNASKED", available: false))]}
            """)
        #expect(catalog.onMissingRuntime(["HERE", "UNAVAILABLE", "REMOVED", "UNLISTED"]) == ["UNAVAILABLE", "REMOVED"])
    }

    @Test func parsesEveryPart() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("a", "U-A"))]}"#)
        #expect(catalog.deviceTypes.map(\.name) == ["iPhone 17", "iPhone Duo"])
        #expect(catalog.runtimes.map(\.identifier) == ["rt-26-5", "rt-27-0", "rt-27-1", "rt-28-0", "rt-tv"])
        #expect(catalog.runtimes[1].supportedDeviceTypes == [Self.iPhone17])
        #expect(catalog.devices == [SimCatalog.Device(name: "a", udid: "U-A", runtime: "rt-27-0", isAvailable: true)])
    }

    @Test func malformedEntriesAreDroppedNotFatal() throws {
        let catalog = try SimCatalog.parse(Data("""
        {"devicetypes":[{"name":"ok","identifier":"t"},{"nope":1}],
         "runtimes":[{"identifier":"r","version":"1.0","isAvailable":true,"name":"iOS 1.0"},7],
         "devices":{"r":[{"name":"d","udid":"U"},{"udid":5}],"broken":"x"}}
        """.utf8))
        #expect(catalog.deviceTypes.map(\.identifier) == ["t"])
        #expect(catalog.runtimes.map(\.identifier) == ["r"])
        #expect(catalog.runtimes.first?.platform == "iOS", "platform falls back to the name's first word")
        #expect(catalog.runtimes.first?.supportedDeviceTypes == [])
        #expect(catalog.devices == [SimCatalog.Device(name: "d", udid: "U", runtime: "r", isAvailable: true)])
    }

    @Test func notJSONThrows() {
        #expect(throws: (any Error).self) { try SimCatalog.parse(Data("simctl exploded".utf8)) }
        #expect(throws: (any Error).self) { try SimCatalog.parse(Data("[]".utf8)) }
    }

    /// Simulator isolation rewrites only names that are a device type's (never an identifier or a device's own name).
    @Test func onlyADeviceTypeNameIsOne() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("My Phone", "U-1"))]}"#)
        #expect(SimDestination.isDeviceType("iPhone 17", in: catalog))
        #expect(!SimDestination.isDeviceType(Self.iPhone17, in: catalog))
        #expect(!SimDestination.isDeviceType("My Phone", in: catalog))
        #expect(!SimDestination.isDeviceType("iPhone", in: catalog))
    }

    @Test func versionsCompareAsNumbers() {
        #expect(SimEnsure.versionKey("27.10") > SimEnsure.versionKey("27.2"))
        #expect(SimEnsure.versionKey("com.apple.CoreSimulator.SimRuntime.iOS-27-10") > SimEnsure.versionKey("com.apple.CoreSimulator.SimRuntime.iOS-27-2"))
        #expect(SimEnsure.versionKey("27") < SimEnsure.versionKey("27.0.1"))
        #expect(SimEnsure.versionKey("none") == [])
    }

    // MARK: - Create

    @Test func missingCreatesOnTheNewestIOSRuntimeSupportingTheType() throws {
        #expect(try plan(Self.catalog()) == .create(typeID: Self.iPhone17, runtimeID: "rt-27-0", runtimeName: "iOS 27.0"))
        #expect(try plan(Self.catalog(), type: "iPhone Duo") == .create(typeID: Self.iPhoneDuo, runtimeID: "rt-27-1", runtimeName: "iOS 27.1"))
    }

    @Test func typeByIdentifier() throws {
        #expect(try plan(Self.catalog(), type: Self.iPhoneDuo) == .create(typeID: Self.iPhoneDuo, runtimeID: "rt-27-1", runtimeName: "iOS 27.1"))
    }

    @Test func unknownTypeOrNoRuntime() throws {
        #expect(throws: SimEnsureError.unknownType("iPhone 1")) { try plan(Self.catalog(), type: "iPhone 1") }
        let bare = try SimCatalog.parse(Data(#"{"devicetypes":[{"name":"iPhone 17","identifier":"t"}],"runtimes":[],"devices":{}}"#.utf8))
        #expect(throws: SimEnsureError.noRuntime(type: "iPhone 17", runtime: nil)) { try plan(bare) }
    }

    /// #1104: an unknown type names the ones an available iOS runtime runs (tvOS-only and unavailable-only types never).
    @Test func anUnknownTypeNamesTheValidOnes() throws {
        #expect(SimEnsure.unknownTypeMessage("iPhone 1", in: try Self.catalog())
            == "no simulator device type named 'iPhone 1'; device types: iPhone 17, iPhone Duo")
        let odd = try SimCatalog.parse(Data("""
            {"devicetypes":[{"name":"Apple TV","identifier":"tv"},{"name":"iPhone 9","identifier":"old"},
              {"name":"iPad Pro","identifier":"pad"},{"name":"iPad Pro","identifier":"pad"}],
             "runtimes":[
              {"platform":"tvOS","isAvailable":true,"version":"27.0","name":"tvOS 27.0","identifier":"rt-tv","supportedDeviceTypes":[{"identifier":"tv"}]},
              {"platform":"iOS","isAvailable":false,"version":"12.0","name":"iOS 12.0","identifier":"rt-12","supportedDeviceTypes":[{"identifier":"old"}]},
              {"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"pad"}]}
             ],"devices":{}}
            """.utf8))
        #expect(SimEnsure.unknownTypeMessage("x", in: odd) == "no simulator device type named 'x'; device types: iPad Pro")
        let none = try SimCatalog.parse(Data(#"{"devicetypes":[],"runtimes":[],"devices":{}}"#.utf8))
        #expect(SimEnsure.unknownTypeMessage("x", in: none) == "no simulator device type named 'x'")
    }

    @Test func runtimeSpecForms() throws {
        let want = SimEnsurePlan.create(typeID: Self.iPhone17, runtimeID: "rt-26-5", runtimeName: "iOS 26.5")
        #expect(try plan(Self.catalog(), runtime: "rt-26-5") == want)
        #expect(try plan(Self.catalog(), runtime: "26.5") == want)
        #expect(try plan(Self.catalog(), runtime: "iOS 26.5") == want)
    }

    @Test func runtimeSpecErrors() throws {
        #expect(throws: SimEnsureError.unknownRuntime("25.0")) { try plan(Self.catalog(), runtime: "25.0") }
        #expect(throws: SimEnsureError.unknownRuntime("28.0"), "unavailable runtime") { try plan(Self.catalog(), runtime: "28.0") }
        #expect(throws: SimEnsureError.noRuntime(type: "iPhone 17", runtime: "27.1"), "runtime lacks the type") {
            try plan(Self.catalog(), runtime: "27.1")
        }
    }

    // MARK: - Reuse

    @Test func existingIsReusedAndRegistered() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-4-iPhone", "OLD"))]}"#)
        #expect(try plan(catalog) == .reuse(udid: "OLD", register: true))
        // The type only matters for a create: an existing simulator is reused even when the type is unknown.
        #expect(try plan(catalog, type: "iPhone 1") == .reuse(udid: "OLD", register: true))
    }

    @Test func existingRegisteredHereIsNotReRegistered() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-4-iPhone", "OLD"))]}"#)
        #expect(try plan(catalog, registry: [entry("OLD", here)]) == .reuse(udid: "OLD", register: false))
    }

    @Test func existingRegisteredToAnotherLiveWorktreeIsRefused() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-4-iPhone", "OLD"))]}"#)
        #expect(throws: SimEnsureError.ownedElsewhere(udid: "OLD", worktree: "/wt/other")) {
            try plan(catalog, registry: [entry("OLD", "/wt/other")], live: ["/wt/other"])
        }
    }

    @Test func existingRegisteredToAGoneWorktreeIsAdopted() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-4-iPhone", "OLD"))]}"#)
        #expect(try plan(catalog, registry: [entry("OLD", "/wt/gone")]) == .reuse(udid: "OLD", register: true))
    }

    @Test func sameNameOnARemovedRuntimeCountsAsMissing() throws {
        let catalog = try Self.catalog(devices: #"{"rt-26-5":[\#(Self.device("ptr-4-iPhone", "STRANDED", available: false))]}"#)
        #expect(try plan(catalog) == .create(typeID: Self.iPhone17, runtimeID: "rt-27-0", runtimeName: "iOS 27.0"))
    }

    @Test func otherNamesAreIgnored() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-44-iPhone", "X")), \#(Self.device("ptr-4-iPhone ", "Y"))]}"#)
        #expect(try plan(catalog) == .create(typeID: Self.iPhone17, runtimeID: "rt-27-0", runtimeName: "iOS 27.0"))
    }

    @Test func sameNameOnTwoRuntimesPicksTheNewest() throws {
        let catalog = try Self.catalog(devices: """
            {"com.apple.CoreSimulator.SimRuntime.iOS-27-2":[\(Self.device("ptr-4-iPhone", "TWO"))],
             "com.apple.CoreSimulator.SimRuntime.iOS-27-10":[\(Self.device("ptr-4-iPhone", "TEN"))]}
            """)
        #expect(try plan(catalog) == .reuse(udid: "TEN", register: true))
    }

    @Test func runtimeSpecLimitsReuse() throws {
        let catalog = try Self.catalog(devices: """
            {"rt-27-0":[\(Self.device("ptr-4-iPhone", "NEW"))],"rt-26-5":[\(Self.device("ptr-4-iPhone", "OLD"))]}
            """)
        #expect(try plan(catalog, runtime: "26.5") == .reuse(udid: "OLD", register: true))
        let onlyNew = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-4-iPhone", "NEW"))]}"#)
        #expect(try plan(onlyNew, runtime: "26.5") == .create(typeID: Self.iPhone17, runtimeID: "rt-26-5", runtimeName: "iOS 26.5"))
    }

    @Test func runtimeVersionSpecPrefersTheRuntimeSupportingTheType() throws {
        // tvOS 27.0 listed first, same version as iOS 27.0: the iOS one (it supports the type) is pinned.
        let catalog = try SimCatalog.parse(Data("""
        {"devicetypes":[{"name":"iPhone 17","identifier":"t17"}],
         "runtimes":[
          {"platform":"tvOS","isAvailable":true,"version":"27.0","name":"tvOS 27.0","identifier":"rt-tv","supportedDeviceTypes":[]},
          {"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-ios","supportedDeviceTypes":[{"identifier":"t17"}]}
         ],
         "devices":{"rt-tv":[\(Self.device("ptr-4-iPhone", "TV"))]}}
        """.utf8))
        #expect(try plan(catalog, runtime: "27.0") == .create(typeID: "t17", runtimeID: "rt-ios", runtimeName: "iOS 27.0"))
        // Unknown type: iOS still wins over tvOS for the same version.
        let ios = try SimCatalog.parse(Data("""
        {"runtimes":[
          {"platform":"tvOS","isAvailable":true,"version":"27.0","name":"tvOS 27.0","identifier":"rt-tv"},
          {"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-ios"}],
         "devices":{"rt-ios":[\(Self.device("ptr-4-iPhone", "IOS"))],"rt-tv":[\(Self.device("ptr-4-iPhone", "TV"))]}}
        """.utf8))
        #expect(try plan(ios, type: "nope", runtime: "27.0") == .reuse(udid: "IOS", register: true))
    }

    @Test func ownerOnAnUnmountedVolumeIsNotGone() throws {
        let catalog = try Self.catalog(devices: #"{"rt-27-0":[\#(Self.device("ptr-4-iPhone", "OLD"))]}"#)
        let owner = "/Volumes/Ext/ptr-4"
        // Neither the worktree nor /Volumes/Ext is a directory: the disk is unmounted, the owner may come back.
        #expect(throws: SimEnsureError.ownedElsewhere(udid: "OLD", worktree: owner)) {
            try plan(catalog, registry: [entry("OLD", owner)])
        }
        // Mounted volume, worktree gone: adopted.
        #expect(try plan(catalog, registry: [entry("OLD", owner)], live: ["/Volumes/Ext"]) == .reuse(udid: "OLD", register: true))
    }

    @Test func ownSimulatorWinsOverANewerOneOwnedElsewhere() throws {
        let catalog = try Self.catalog(devices: """
            {"rt-27-0":[\(Self.device("ptr-4-iPhone", "THEIRS"))],"rt-26-5":[\(Self.device("ptr-4-iPhone", "MINE"))]}
            """)
        let registry = [entry("THEIRS", "/wt/other"), entry("MINE", here)]
        #expect(try plan(catalog, registry: registry, live: ["/wt/other"]) == .reuse(udid: "MINE", register: false))
    }

    // MARK: - Private names

    static let plain = "ptr-a-iPhone 17"
    var suffixed: String { SimDestination.privateNames(prefix: "ptr-", label: "a", name: "iPhone 17", worktree: here)[1] }

    func privatePlan(
        _ devices: [(name: String, udid: String, runtime: String)], runtime: String? = nil,
        registry: [SimRegistry.Entry] = [], live: Set<String> = ["/wt/other"]
    ) throws -> SimNamedPlan {
        let lists = Dictionary(grouping: devices, by: \.runtime)
            .map { "\"\($0.key)\":[\($0.value.map { Self.device($0.name, $0.udid) }.joined(separator: ","))]" }
        return try SimEnsure.privatePlan(
            catalog: Self.catalog(devices: "{\(lists.joined(separator: ","))}"), prefix: "ptr-", label: "a", type: "iPhone 17",
            runtime: runtime, registry: registry, worktree: here, isDirectory: { live.contains($0) })
    }

    func named(_ udid: String, _ worktree: String, _ name: String) -> SimRegistry.Entry {
        SimRegistry.Entry(udid: udid, worktree: worktree, registeredAt: Date(timeIntervalSince1970: 0), name: name)
    }

    @Test func theSuffixIsSixHexDigitsOfTheWorktreeAndTheLabelIsKept() {
        let label = String(repeating: "a", count: 40)
        let one = SimDestination.privateNames(prefix: "ptr-", label: label, name: "iPhone 17", worktree: "/wt/one")
        #expect(one[0] == "ptr-\(label)-iPhone 17")
        #expect(one[1].wholeMatch(of: /ptr-a{40}-iPhone 17-[0-9a-f]{6}/) != nil, "\(one[1])")
        #expect(one == SimDestination.privateNames(prefix: "ptr-", label: label, name: "iPhone 17", worktree: "/wt/one"))
        #expect(one[1] != SimDestination.privateNames(prefix: "ptr-", label: label, name: "iPhone 17", worktree: "/wt/two")[1])
        // Every path gets six digits, leading zeros included.
        #expect((0..<300).allSatisfy {
            SimDestination.privateNames(prefix: "ptr-", label: "a", name: "p", worktree: "/wt/\($0)")[1].count == "ptr-a-p-".count + 6
        })
    }

    /// The daemon's URL paths come decomposed, `realpath` keeps the disk's spelling: one checkout, one suffix.
    @Test func bothUnicodeSpellingsOfAPathGiveOneSuffix() {
        let composed = SimDestination.privateNames(prefix: "ptr-", label: "a", name: "p", worktree: "/wt/caf\u{e9}")
        #expect(composed == SimDestination.privateNames(prefix: "ptr-", label: "a", name: "p", worktree: "/wt/cafe\u{301}"))
    }

    /// `OS=` naming a runtime the owner has no simulator on: still not a second simulator of its name.
    @Test func aRuntimeTheOwnerLacksStillGetsTheSuffixedName() throws {
        #expect(try privatePlan(
            [(Self.plain, "THEIRS", "rt-27-0")], runtime: "26.5", registry: [named("THEIRS", "/wt/other", Self.plain)])
            == SimNamedPlan(name: suffixed, plan: .create(typeID: Self.iPhone17, runtimeID: "rt-26-5", runtimeName: "iOS 26.5")))
        // A gone owner no longer holds the name.
        #expect(try privatePlan(
            [(Self.plain, "THEIRS", "rt-27-0")], runtime: "26.5", registry: [named("THEIRS", "/wt/gone", Self.plain)]).name
            == Self.plain)
    }

    @Test func withoutACollisionTheNameIsPlain() throws {
        let create = SimEnsurePlan.create(typeID: Self.iPhone17, runtimeID: "rt-27-0", runtimeName: "iOS 27.0")
        #expect(try privatePlan([]) == SimNamedPlan(name: Self.plain, plan: create))
        #expect(try privatePlan([(Self.plain, "OLD", "rt-27-0")]) == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "OLD", register: true)))
        // A gone owner's is adopted, not worked around.
        #expect(try privatePlan([(Self.plain, "OLD", "rt-27-0")], registry: [named("OLD", "/wt/gone", Self.plain)])
            == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "OLD", register: true)))
    }

    @Test func aPlainNameOwnedByALiveCheckoutIsSuffixed() throws {
        let theirs = named("THEIRS", "/wt/other", Self.plain)
        #expect(try privatePlan([(Self.plain, "THEIRS", "rt-27-0")], registry: [theirs])
            == SimNamedPlan(name: suffixed, plan: .create(typeID: Self.iPhone17, runtimeID: "rt-27-0", runtimeName: "iOS 27.0")))
        #expect(try privatePlan(
            [(Self.plain, "THEIRS", "rt-27-0"), (suffixed, "MINE", "rt-27-0")], registry: [theirs, named("MINE", here, suffixed)])
            == SimNamedPlan(name: suffixed, plan: .reuse(udid: "MINE", register: false)))
    }

    @Test func theSuffixedSimulatorIsKeptOnceTheOtherCheckoutIsGone() throws {
        let registry = [named("THEIRS", "/wt/other", Self.plain), named("MINE", here, suffixed)]
        let devices = [(Self.plain, "THEIRS", "rt-27-0"), (suffixed, "MINE", "rt-27-0")]
        #expect(try privatePlan(devices, registry: registry, live: [])
            == SimNamedPlan(name: suffixed, plan: .reuse(udid: "MINE", register: false)))
        // Another runtime is created under the same name.
        #expect(try privatePlan(devices, runtime: "26.5", registry: registry, live: [])
            == SimNamedPlan(name: suffixed, plan: .create(typeID: Self.iPhone17, runtimeID: "rt-26-5", runtimeName: "iOS 26.5")))
    }

    @Test func theCheckoutsOwnPlainSimulatorWinsOverItsSuffixedOne() throws {
        let registry = [named("MINE", here, Self.plain), named("EXTRA", here, suffixed)]
        #expect(try privatePlan([(Self.plain, "MINE", "rt-27-0"), (suffixed, "EXTRA", "rt-26-5")], registry: registry)
            == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "MINE", register: false)))
    }

    @Test func aSuffixedNameAlsoOwnedElsewhereIsRefused() throws {
        let registry = [named("THEIRS", "/wt/other", Self.plain), named("TOO", "/wt/other", suffixed)]
        #expect(throws: SimEnsureError.ownedElsewhere(udid: "TOO", worktree: "/wt/other")) {
            try privatePlan([(Self.plain, "THEIRS", "rt-27-0"), (suffixed, "TOO", "rt-27-0")], registry: registry)
        }
        #expect(throws: SimEnsureError.unknownRuntime("25.0")) { try privatePlan([], runtime: "25.0") }
    }

    // MARK: - Ensure lock

    /// Holds `name`'s ensure lock through another open file description (flock contends within one process).
    func holdEnsureLock(_ root: URL, _ name: String) throws -> Int32 {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let fd = try FileLock.open(root.appending(path: SimEnsure.lockName(for: name)).path, flags: O_RDWR | O_CREAT)
        try FileLock.lock(fd)
        return fd
    }

    @Test func ensureLockGivesUpAfterTheTimeout() throws {
        let root = TempRoot()
        let holder = try holdEnsureLock(root.url, "n")
        defer { FileLock.close(holder) }
        var slept: [Duration] = [], waits = 0, ran = false
        #expect(throws: SimRegistry.EnsureLockTimeout.self) {
            try SimRegistry(root: root.url).withEnsureLock(
                name: "n", timeout: .seconds(1), poll: .milliseconds(250), onWait: { waits += 1 }, sleep: { slept.append($0) }, { ran = true }
            )
        }
        #expect(!ran)
        #expect(slept == Array(repeating: .milliseconds(250), count: 4))
        #expect(waits == 1, "the wait is announced once")
    }

    @Test func ensureLockRunsOnceTheHolderLetsGo() throws {
        let root = TempRoot()
        var holder: Int32? = try holdEnsureLock(root.url, "n")
        var sleeps = 0
        let value = try SimRegistry(root: root.url).withEnsureLock(
            name: "n", timeout: .seconds(10), poll: .milliseconds(100), onWait: {},
            sleep: { _ in
                sleeps += 1
                if sleeps == 2, let fd = holder { FileLock.close(fd); holder = nil }
                // After the release a child forked by a parallel CLI test may hold the fd until its exec: wait for real.
                if sleeps > 2 { usleep(10_000) }
            }, { 42 }
        )
        #expect(value == 42)
        #expect(sleeps >= 2, "waited while held, ran once released")
    }

    @Test func ensureLockFreeNeverWaits() throws {
        let root = TempRoot()
        // Another name's lock never blocks this one. One acquire of a never-opened `n` only: re-acquiring a just-released
        // lock can fail while a child forked by a parallel CLI test still holds our fd until its exec.
        let other = try holdEnsureLock(root.url, "other")
        defer { FileLock.close(other) }
        var waited = false
        let value = try SimRegistry(root: root.url).withEnsureLock(
            name: "n", timeout: .seconds(1), poll: .milliseconds(100), onWait: { waited = true }, sleep: { _ in waited = true }, { "ran" }
        )
        #expect(value == "ran" && !waited)
    }

    // MARK: - Lock name

    @Test func lockNameIsStableAndFileSafe() {
        let name = SimEnsure.lockName(for: "ptr-4 / iPhone")
        #expect(name == SimEnsure.lockName(for: "ptr-4 / iPhone"))
        #expect(name != SimEnsure.lockName(for: "ptr-5 / iPhone"))
        #expect(name.hasPrefix(".sim-ensure-"))
        #expect(name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." })
    }
}
