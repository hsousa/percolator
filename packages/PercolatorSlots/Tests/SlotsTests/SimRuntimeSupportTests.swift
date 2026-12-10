import Foundation
@testable import Slots
import Testing

/// #1065 (ADR 0031): which simulator runtimes the active Xcode can run, and private sims picking one it can.
@Suite(.timeLimit(.minutes(1))) struct SimRuntimeSupportTests {
    static let type17 = "type-17"

    /// A fake `DEVELOPER_DIR` whose iOS simulator SDK is `ios` (`MaximumDeploymentTarget` `<ios>.99` unless `maximum`).
    static func makeXcode(in parent: URL, _ name: String, ios: String?, maximum: String? = nil, tvOS: String? = nil) throws -> URL {
        let developer = parent.appending(path: "\(name).app/Contents/Developer")
        for (platform, version) in [("iPhoneSimulator", ios), ("AppleTVSimulator", tvOS)] {
            guard let version else { continue }
            let sdk = developer.appending(path: "Platforms/\(platform).platform/Developer/SDKs/\(platform).sdk")
            try FileManager.default.createDirectory(at: sdk, withIntermediateDirectories: true)
            var settings: [String: Any] = ["Version": version]
            if maximum != "" { settings["MaximumDeploymentTarget"] = maximum ?? "\(version).99" }
            try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0)
                .write(to: sdk.appending(path: "SDKSettings.plist"))
        }
        return developer
    }

    static func temp() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-runtime-support-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// iOS 26.0 and 27.0 both run iPhone 17; `devices` = (name, udid, runtime id).
    static func catalog(_ devices: [(String, String, String)] = []) throws -> SimCatalog {
        let lists = Dictionary(grouping: devices, by: \.2).map { runtime, list in
            "\"\(runtime)\":[" + list.map { #"{"name":"\#($0.0)","udid":"\#($0.1)","isAvailable":true,"state":"Shutdown"}"# }
                .joined(separator: ",") + "]"
        }
        return try SimCatalog.parse(Data("""
        {"devicetypes":[{"name":"iPhone 15","identifier":"type-15"},{"name":"iPhone 17","identifier":"\(type17)"}],
         "runtimes":[
          {"platform":"iOS","isAvailable":true,"version":"26.0","name":"iOS 26.0","identifier":"rt-26","supportedDeviceTypes":[{"identifier":"type-15"},{"identifier":"\(type17)"}]},
          {"platform":"iOS","isAvailable":true,"version":"27.0","name":"iOS 27.0","identifier":"rt-27","supportedDeviceTypes":[{"identifier":"\(type17)"}]},
          {"platform":"tvOS","isAvailable":true,"version":"29.0","name":"tvOS 29.0","identifier":"rt-tv","supportedDeviceTypes":[]}
         ],
         "devices":{\(lists.joined(separator: ","))}}
        """.utf8))
    }

    static let xcode26 = SimRuntimeSupport(maximum: ["iOS": SimEnsure.versionKey("26.4.99")])
    static let xcode27 = SimRuntimeSupport(maximum: ["iOS": SimEnsure.versionKey("27.2.99")])

    let here = "/wt/here"
    static let plain = "ptr-a-iPhone 17"

    func privatePlan(
        _ catalog: SimCatalog, support: SimRuntimeSupport, runtime: String? = nil, registry: [SimRegistry.Entry] = []
    ) throws -> SimNamedPlan {
        try SimEnsure.privatePlan(
            catalog: catalog, prefix: "ptr-", label: "a", type: "iPhone 17", runtime: runtime, registry: registry, worktree: here,
            isDirectory: { _ in false }, support: support)
    }

    func mine(_ udid: String, runtime: String? = nil) -> SimRegistry.Entry {
        var entry = SimRegistry.Entry(udid: udid, worktree: here, registeredAt: Date(timeIntervalSince1970: 0), name: Self.plain)
        entry.runtime = runtime
        return entry
    }

    // MARK: - Reading the SDKs

    @Test func theLimitIsEachSimulatorSDKsMaximumDeploymentTarget() throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let support = SimRuntimeSupport.read(developerDir: try Self.makeXcode(in: dir, "Xcode-26", ios: "26.4", tvOS: "26.4").path)
        #expect(support.maximum == ["iOS": [26, 4, 99], "tvOS": [26, 4, 99]])
        // No `MaximumDeploymentTarget`: the SDK version, any patch of it.
        let versionOnly = SimRuntimeSupport.read(developerDir: try Self.makeXcode(in: dir, "Old", ios: "26.4", maximum: "").path)
        #expect(versionOnly.maximum == ["iOS": [26, 4]])
        #expect(versionOnly.supports(platform: "iOS", version: "26.4.1"))
        #expect(!versionOnly.supports(platform: "iOS", version: "26.5"))
    }

    /// Fail open: what can't be read limits nothing (today's newest-installed behaviour).
    @Test func aMissingOrUnreadableSDKLimitsNothing() throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(SimRuntimeSupport.read(developerDir: dir.appending(path: "nope").path) == .any)
        #expect(SimRuntimeSupport.read(developerDir: nil) == .any)
        let developer = try Self.makeXcode(in: dir, "Broken", ios: "26.4")
        let plist = developer.appending(path: "Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator.sdk/SDKSettings.plist")
        try Data("not a plist".utf8).write(to: plist)
        #expect(SimRuntimeSupport.read(developerDir: developer.path) == .any)
        try PropertyListSerialization.data(fromPropertyList: ["Version": "x"], format: .xml, options: 0).write(to: plist)
        #expect(SimRuntimeSupport.read(developerDir: developer.path) == .any, "no number in it")
    }

    @Test func supportComparesTheRuntimeVersionOnItsPlatform() {
        let support = Self.xcode26
        #expect(support.supports(platform: "iOS", version: "26.4"))
        #expect(support.supports(platform: "iOS", version: "26.4.1"))
        #expect(support.supports(platform: "iOS", version: "18.0"))
        #expect(!support.supports(platform: "iOS", version: "26.5"))
        #expect(!support.supports(platform: "iOS", version: "27.0"))
        #expect(support.supports(platform: "tvOS", version: "29.0"), "no tvOS SDK read: no limit")
        #expect(SimRuntimeSupport.any.supports(platform: "iOS", version: "99.0"))
    }

    /// The registry fast path has only the runtime identifier.
    @Test func supportFromARuntimeIdentifier() {
        #expect(Self.xcode26.supports(runtimeID: "com.apple.CoreSimulator.SimRuntime.iOS-26-0"))
        #expect(!Self.xcode26.supports(runtimeID: "com.apple.CoreSimulator.SimRuntime.iOS-27-0"))
        #expect(Self.xcode26.supports(runtimeID: "com.apple.CoreSimulator.SimRuntime.tvOS-27-0"))
        #expect(!Self.xcode26.supports(runtimeID: "rt-27"), "no platform in it: an iOS one (private sims are)")
        #expect(Self.xcode26.supports(runtimeID: "rt-26"))
    }

    @Test func theDeveloperDirIsDEVELOPERDIRElseTheSelectedOne() {
        #expect(SimRuntimeSupport.developerDir(environment: ["DEVELOPER_DIR": "/X.app/Contents/Developer"], selected: { "/Y" })
            == "/X.app/Contents/Developer")
        #expect(SimRuntimeSupport.developerDir(environment: ["DEVELOPER_DIR": ""], selected: { "/Y" }) == "/Y")
        #expect(SimRuntimeSupport.developerDir(environment: [:], selected: { nil }) == nil)
    }

    // MARK: - Ensure

    /// Two Xcodes, one checkout: each gets a sim on a runtime it runs, under the one plain name; switching back reuses.
    @Test func eachXcodeGetsASimItCanRunAndSwitchingBackReusesIt() throws {
        // The newer Xcode first: the newest runtime.
        #expect(try privatePlan(Self.catalog(), support: Self.xcode27)
            == SimNamedPlan(name: Self.plain, plan: .create(typeID: Self.type17, runtimeID: "rt-27", runtimeName: "iOS 27.0")))
        // The older one can't run the 27.0 sim: its own on 26.0, same name.
        let one = try Self.catalog([(Self.plain, "ON-27", "rt-27")])
        let registry = [mine("ON-27", runtime: "rt-27")]
        #expect(try privatePlan(one, support: Self.xcode26, registry: registry)
            == SimNamedPlan(name: Self.plain, plan: .create(typeID: Self.type17, runtimeID: "rt-26", runtimeName: "iOS 26.0")))
        // Both exist: each Xcode reuses its own.
        let both = try Self.catalog([(Self.plain, "ON-27", "rt-27"), (Self.plain, "ON-26", "rt-26")])
        let registered = registry + [mine("ON-26", runtime: "rt-26")]
        #expect(try privatePlan(both, support: Self.xcode27, registry: registered)
            == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "ON-27", register: false)))
        #expect(try privatePlan(both, support: Self.xcode26, registry: registered)
            == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "ON-26", register: false)))
    }

    /// A runtime installed after the sim was made doesn't make a second one: reuse any the Xcode runs.
    @Test func aSimOnAnOlderSupportedRuntimeIsReused() throws {
        let catalog = try Self.catalog([(Self.plain, "ON-26", "rt-26")])
        #expect(try privatePlan(catalog, support: Self.xcode27, registry: [mine("ON-26")])
            == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "ON-26", register: false)))
    }

    @Test func anExplicitRuntimeIgnoresTheLimit() throws {
        #expect(try privatePlan(Self.catalog(), support: Self.xcode26, runtime: "27.0")
            == SimNamedPlan(name: Self.plain, plan: .create(typeID: Self.type17, runtimeID: "rt-27", runtimeName: "iOS 27.0")))
        let catalog = try Self.catalog([(Self.plain, "ON-27", "rt-27")])
        #expect(try privatePlan(catalog, support: Self.xcode26, runtime: "27.0", registry: [mine("ON-27")])
            == SimNamedPlan(name: Self.plain, plan: .reuse(udid: "ON-27", register: false)))
    }

    @Test func noSupportedRuntimeIsNoRuntime() throws {
        let xcode25 = SimRuntimeSupport(maximum: ["iOS": [25, 0, 99]])
        #expect(throws: SimEnsureError.noRuntime(type: "iPhone 17", runtime: nil)) {
            try privatePlan(Self.catalog(), support: xcode25)
        }
        #expect(SimEnsureError.noRuntime(type: "iPhone 17", runtime: nil).message.contains("the active Xcode runs"))
    }

    /// A name another live worktree owns stays refused when its device is on a runtime this Xcode can't run.
    @Test func aNameOwnedElsewhereOnAnUnsupportedRuntimeIsStillRefused() throws {
        let catalog = try Self.catalog([("MySim", "THEIRS", "rt-27")])
        let theirs = SimRegistry.Entry(udid: "THEIRS", worktree: "/wt/other", registeredAt: Date(timeIntervalSince1970: 0), name: "MySim")
        #expect(throws: SimEnsureError.ownedElsewhere(udid: "THEIRS", worktree: "/wt/other")) {
            try SimEnsure.plan(
                catalog: catalog, name: "MySim", type: "iPhone 17", runtime: nil, registry: [theirs], worktree: here,
                isDirectory: { $0 == "/wt/other" }, support: Self.xcode26)
        }
        // A gone owner's is no obstacle: a create on a runtime this Xcode runs.
        #expect(try SimEnsure.plan(
            catalog: catalog, name: "MySim", type: "iPhone 17", runtime: nil, registry: [theirs], worktree: here,
            isDirectory: { _ in false }, support: Self.xcode26)
            == .create(typeID: Self.type17, runtimeID: "rt-26", runtimeName: "iOS 26.0"))
    }

    /// An SDK whose version is a bare major runs every minor of it.
    @Test func aBareMajorLimitAllowsItsMinors() {
        let support = SimRuntimeSupport(maximum: ["iOS": [27]])
        #expect(support.supports(platform: "iOS", version: "27.0"))
        #expect(support.supports(platform: "iOS", version: "27"))
        #expect(!support.supports(platform: "iOS", version: "28.0"))
    }

    /// `xcrun` also takes the app bundle as `DEVELOPER_DIR`.
    @Test func aDeveloperDirNamingTheAppReadsItsContentsDeveloper() throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try Self.makeXcode(in: dir, "Xcode-26", ios: "26.4")
        #expect(SimRuntimeSupport.read(developerDir: dir.appending(path: "Xcode-26.app").path).maximum == ["iOS": [26, 4, 99]])
    }

    /// #1030 still holds: a sim whose runtime was removed is replaced on a supported one.
    @Test func aSimOnARemovedRuntimeIsStillReplaced() throws {
        let catalog = try SimCatalog.parse(Data("""
        {"devicetypes":[{"name":"iPhone 17","identifier":"\(Self.type17)"}],
         "runtimes":[{"platform":"iOS","isAvailable":true,"version":"26.0","name":"iOS 26.0","identifier":"rt-26","supportedDeviceTypes":[{"identifier":"\(Self.type17)"}]}],
         "devices":{"rt-removed":[{"name":"\(Self.plain)","udid":"STRANDED","isAvailable":false}]}}
        """.utf8))
        #expect(try privatePlan(catalog, support: Self.xcode26, registry: [mine("STRANDED", runtime: "rt-removed")])
            == SimNamedPlan(name: Self.plain, plan: .create(typeID: Self.type17, runtimeID: "rt-26", runtimeName: "iOS 26.0")))
    }

    @Test func theDefaultTypeIsTheNewestSupportedRuntimesHighestIPhone() throws {
        #expect(SimEnsure.defaultType(in: try Self.catalog(), support: Self.xcode27) == "iPhone 17")
        // 26.0 also runs the iPhone 15; 17 is the higher model.
        #expect(SimEnsure.defaultType(in: try Self.catalog(), support: Self.xcode26) == "iPhone 17")
        #expect(SimEnsure.defaultType(in: try Self.catalog(), support: SimRuntimeSupport(maximum: ["iOS": [25]])) == nil)
    }

    // MARK: - Registry

    @Test func olderEntriesLoadWithoutARuntimeAndAUseRecordsIt() throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"[{"udid":"OLD","worktree":"/wt/here","registeredAt":"2026-11-01T00:00:00Z","name":"ptr-a-iPhone 17"}]"#.utf8)
            .write(to: dir.appending(path: "sims.json"))
        let sims = SimRegistry(root: dir)
        let old = try #require(try sims.entries().first)
        #expect(old.udid == "OLD" && old.runtime == nil)
        try sims.touch(udid: "OLD", name: Self.plain, runtime: "rt-26")
        #expect(try sims.entries().first?.runtime == "rt-26")
        // A use without one keeps it.
        try sims.touch(udid: "OLD", name: Self.plain)
        #expect(try sims.entries().first?.runtime == "rt-26")
    }

    @Test func oneNameHoldsAnEntryPerRuntime() throws {
        let dir = try Self.temp()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sims = SimRegistry(root: dir)
        try sims.register(udid: "ON-27", worktree: here, name: Self.plain, runtime: "rt-27")
        try sims.register(udid: "ON-26", worktree: here, name: Self.plain, runtime: "rt-26")
        #expect(try sims.entries().map { "\($0.udid) \($0.runtime ?? "-")" } == ["ON-27 rt-27", "ON-26 rt-26"])
        // Registering again without a runtime keeps the recorded one, as the name.
        try sims.register(udid: "ON-26", worktree: here)
        #expect(try sims.entries().first { $0.udid == "ON-26" }.map { "\($0.name ?? "-") \($0.runtime ?? "-")" } == "\(Self.plain) rt-26")
        try sims.remove(udids: ["ON-27", "ON-26"])
        #expect(try sims.entries().isEmpty)
    }
}
