import Darwin
import Foundation
import Slots
import SlotsClient
import Testing

/// Slimming private simulators (ADR 0045, #1321): the service table and its merge rules (`SlotsSimServices`), the
/// `disabled.plist` writer (`SimServices`, temp launchd and devices roots), drift parsing and the registry field.
@Suite(.timeLimit(.minutes(1))) struct SimServicesTests {
    /// CoreSimulator's own entries (paired-watch companion daemons, written `false` at boot): never ours.
    static let coreSimulatorLabels = [
        "com.apple.nanonewscd", "com.apple.companionmessagesd", "com.apple.bulletindistributord", "com.apple.security.otpaird",
        "com.apple.brook.brookcompaniond", "com.apple.NPKCompanionAgent", "com.apple.nanomapscd", "com.apple.pairedsyncd",
        "com.apple.eventkitsyncd", "com.apple.companionfindlocallyd", "com.apple.appconduitd", "com.apple.schooltimed",
        "com.apple.nanosystemsettingsd", "com.apple.companionappd", "com.apple.nanoappregistryd", "com.apple.pairedunlockd",
        "com.apple.addressbooksyncd",
    ]

    // MARK: table

    @Test func idsAreUniqueAndSubgroupsNameTheirGroup() {
        let ids = SlotsSimServices.ids
        #expect(Set(ids).count == ids.count)
        for group in SlotsSimServices.table {
            #expect(!group.id.contains("."))
            for subgroup in group.subgroups {
                #expect(subgroup.id.hasPrefix(group.id + "."))
                // ADR 0046: only a kept group's subgroup sets its own default, and only to off.
                if let own = subgroup.keptByDefault { #expect(group.keptByDefault && !own, "\(subgroup.id)") }
            }
        }
        #expect(SlotsSimServices.isKnown("connectivity.watch") && !SlotsSimServices.isKnown("connectivity.nope"))
    }

    @Test func theTableNeverListsCoreSimulatorsOwnLabelsOrTheCoreOfTheSystem() {
        let labels = SlotsSimServices.allLabels
        #expect(labels.isDisjoint(with: Self.coreSimulatorLabels))
        for core in ["com.apple.SpringBoard", "com.apple.backboardd", "com.apple.sharingd", "com.apple.mobile.installd", "com.apple.lsd"] {
            #expect(!labels.contains(core), "\(core) must keep running")
        }
    }

    /// #1309: with it off, `simctl install` on an iPhone simulator hangs (a test run never starts).
    @Test func theWatchRegistryStaysRunningSoInstallsFinish() {
        #expect(!SlotsSimServices.allLabels.contains("com.apple.nanoregistryd"))
    }

    /// #1346: with it off, SpringBoard and mobiletimerd retry its XPC lookup without pause (~3 cores per idle device).
    @Test func sleepStaysRunningAndAnEarlierWriteIsUndone() {
        #expect(!SlotsSimServices.allLabels.contains("com.apple.sleepd"))
        #expect(SimServices.merged(["com.apple.sleepd": true], disabling: [])["com.apple.sleepd"] == nil)
        let slimmed = SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff)
        #expect(SimServices.merged(["com.apple.sleepd": true], disabling: slimmed)["com.apple.sleepd"] == nil)
    }

    /// A device written by an earlier table keeps a label off until a write removes it.
    @Test func aRetiredLabelWeDisabledEarlierRunsAgain() {
        let result = SimServices.merged(
            ["com.apple.nanoregistryd": true, "com.apple.wcd": true, "other.label": true], disabling: ["com.apple.wcd"])
        #expect(result["com.apple.nanoregistryd"] == nil && result["com.apple.wcd"] as? Bool == true)
        #expect(result["other.label"] as? Bool == true)
        #expect(SimServices.merged(["com.apple.nanoregistryd": false], disabling: [])["com.apple.nanoregistryd"] as? Bool == false)
    }

    @Test func theDefaultsTurnEveryGroupOffButStoreKitAndSafari() {
        let off = Set(SlotsSimServices.defaultOff)
        #expect(!off.contains("storekit") && !off.contains("safari"))
        for group in SlotsSimServices.table where !group.keptByDefault {
            #expect(off.contains(group.id))
            for subgroup in group.subgroups { #expect(off.contains(subgroup.id)) }
        }
        #expect(SlotsSimServices.offNames(SlotsSimServices.defaultOff).count == 15)
    }

    /// #1364: a kept group's subgroup can be off by default; a group override still carries it, its own override wins.
    @Test func aSubgroupsOwnDefaultBeatsItsGroupsUntilSomeoneSetsEither() {
        let off = Set(SlotsSimServices.defaultOff)
        #expect(!off.contains("storekit") && off.contains("storekit.appstore"))
        #expect(!off.contains("safari") && off.contains("safari.services"))
        #expect(SlotsSimServices.offNames(SlotsSimServices.defaultOff).suffix(2) == ["storekit.appstore", "safari.services"])
        #expect(!SlotsSimServices.offList(overrides: ["storekit": true]).contains("storekit.appstore"))
        #expect(!SlotsSimServices.offList(overrides: ["safari.services": true]).contains("safari.services"))
        let storeOff = SlotsSimServices.offList(overrides: ["storekit": false])
        #expect(storeOff.contains("storekit") && storeOff.contains("storekit.appstore"))
        let keptAlone = SlotsSimServices.offList(overrides: ["storekit": false, "storekit.appstore": true])
        #expect(keptAlone.contains("storekit") && !keptAlone.contains("storekit.appstore"))
        // The kept part's labels run; the subgroup's go.
        let disabled = SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff)
        #expect(!disabled.contains("com.apple.storekitd") && !disabled.contains("com.apple.appstored"))
        #expect(!disabled.contains("com.apple.webinspectord"))
        #expect(disabled.contains("com.apple.webkit.webpushd"))
    }

    /// #1364: what a slimmed idle device still ran, checked on iPhone and iPad (install, launch, UI tests, share sheet,
    /// keyboard, Safari, network).
    @Test func theDefaultsAlsoStopTheServicesASlimmedIdleDeviceStillRan() {
        let disabled = SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff)
        let added = [
            "com.apple.assistantd", "com.apple.routined", "com.apple.passd", "com.apple.financed", "com.apple.SafariBookmarksSyncAgent",
            "com.apple.webkit.webpushd", "com.apple.webprivacyd", "com.apple.webkit.adattributiond", "com.apple.Safari.passwordbreachd",
            "com.apple.safarifetcherd", "com.apple.amsengagementd", "com.apple.appstorecomponentsd",
            "com.apple.dmd", "com.apple.cmfsyncagent", "com.apple.ClipServices.clipserviced", "com.apple.deviceaccessd",
            "com.apple.apsd", "com.apple.telephonyutilities.callservicesd",
        ]
        for label in added { #expect(disabled.contains(label), "\(label)") }
        // Keeping a subgroup brings its labels back even when another off id lists them.
        let kept = SlotsSimServices.disabledLabels(off: SlotsSimServices.offList(overrides: ["storekit.appstore": true]))
        #expect(!kept.contains("com.apple.amsengagementd") && !kept.contains("com.apple.appstorecomponentsd"))
    }

    @Test func aGroupOverrideCarriesItsSubgroupsAndASubgroupOverrideWins() {
        let off = SlotsSimServices.offList(overrides: ["health": true, "health.home": false, "icloud.cloudkit": true, "nope": false])
        #expect(!off.contains("health") && !off.contains("health.fitness"))
        #expect(off.contains("health.home"))
        #expect(off.contains("icloud") && off.contains("icloud.drive") && !off.contains("icloud.cloudkit"))
        let kept = SlotsSimServices.offList(overrides: ["storekit": false])
        #expect(kept.contains("storekit"))
        // Table order, not the overrides' order.
        #expect(off == SlotsSimServices.ids.filter(off.contains))
    }

    @Test func aLabelAKeptIdListsStaysEnabled() {
        let defaults = SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff)
        // In icloud and safari.services: off by default, running once either is kept.
        #expect(defaults.contains("com.apple.SafariBookmarksSyncAgent"))
        let web = SlotsSimServices.disabledLabels(off: SlotsSimServices.offList(overrides: ["safari.services": true]))
        #expect(!web.contains("com.apple.SafariBookmarksSyncAgent") && web.contains("com.apple.cloudd"))
        #expect(defaults.contains("com.apple.cloudd") && defaults.contains("com.apple.chronod"))
        // cloudd is CloudKit's and iCloud Drive's: keeping Drive keeps it.
        let drive = SlotsSimServices.disabledLabels(off: SlotsSimServices.offList(overrides: ["icloud.drive": true]))
        #expect(!drive.contains("com.apple.cloudd") && !drive.contains("com.apple.bird"))
        #expect(drive.contains("com.apple.ckdiscretionaryd"))
        // A newer writer's id is ignored.
        #expect(SlotsSimServices.disabledLabels(off: ["future.thing"]).isEmpty)
        #expect(defaults.isSubset(of: SlotsSimServices.allLabels))
    }

    @Test func theNoteNamesTheOffGroupsThenLoneSubgroups() throws {
        let defaults = try #require(SlotsSimServices.note(off: SlotsSimServices.defaultOff))
        #expect(defaults.hasPrefix("simulator slimmed: 15 service groups off (widgets, siri, spotlight, icloud, pim, family,"))
        #expect(defaults.contains("other, storekit.appstore, safari.services)"))
        #expect(defaults.hasSuffix("); keep one with simulator_services"))
        #expect(SlotsSimServices.note(off: ["icloud.drive"]) == "simulator slimmed: 1 service group off (icloud.drive); keep one with simulator_services")
        #expect(SlotsSimServices.note(off: ["pim", "pim.mail", "photos"]) == "simulator slimmed: 2 groups off (pim, photos); keep one with simulator_services")
        #expect(SlotsSimServices.note(off: []) == nil)
    }

    // MARK: merge

    @Test func theMergeKeepsEntriesItDoesNotOwn() {
        let existing: [String: Any] = [
            "com.apple.companionappd": false, // CoreSimulator's
            "com.apple.cloudd": false, // someone enabled it: not ours to flip
            "com.apple.chronod": true, // ours, now kept: removed
            "com.example.other": true, // not in the table
            "com.apple.weatherd": "junk", // not a bool: ours to set
        ]
        let result = SimServices.merged(existing, disabling: ["com.apple.cloudd", "com.apple.weatherd", "com.apple.bird"])
        #expect(result["com.apple.companionappd"] as? Bool == false)
        #expect(result["com.apple.cloudd"] as? Bool == false)
        #expect(result["com.apple.chronod"] == nil)
        #expect(result["com.example.other"] as? Bool == true)
        #expect(result["com.apple.weatherd"] as? Bool == true && result["com.apple.bird"] as? Bool == true)
    }

    // MARK: writer

    struct Roots {
        let dir: URL
        let paths: SimServices.Paths
        static let udid = "1A2B3C4D-0000-4000-8000-00000000ABCD"

        init() throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-services-\(UUID().uuidString)")
            paths = SimServices.Paths(launchdRoot: dir.appending(path: "tmp"), devicesRoot: dir.appending(path: "devices"))
            try FileManager.default.createDirectory(at: paths.launchdRoot, withIntermediateDirectories: true)
        }

        func setState(_ state: Int, udid: String = Roots.udid) throws {
            let folder = paths.devicesRoot.appending(path: udid)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: ["state": state, "UDID": udid], format: .xml, options: 0)
            try data.write(to: folder.appending(path: "device.plist"))
        }

        var file: URL { paths.disabledPlist(udid: Roots.udid) }

        func read() throws -> [String: Any] {
            try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: file), format: nil) as? [String: Any])
        }

        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    @Test func aShutDownDeviceGetsItsFileInANewPrivateFolder() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setState(1)
        #expect(SimServices.deviceState(udid: Roots.udid, paths: roots.paths) == .shutdown)
        #expect(SimServices.write(udid: Roots.udid, off: SlotsSimServices.defaultOff, paths: roots.paths) == .written)
        let written = try roots.read()
        #expect(Set(written.keys) == SlotsSimServices.disabledLabels(off: SlotsSimServices.defaultOff))
        #expect(written.values.allSatisfy { $0 as? Bool == true })
        var info = stat()
        #expect(stat(roots.file.deletingLastPathComponent().path, &info) == 0 && info.st_mode & 0o777 == 0o700)
        // Again: nothing to change.
        #expect(SimServices.write(udid: Roots.udid, off: SlotsSimServices.defaultOff, paths: roots.paths) == .unchanged)
        // Fewer off: our now-kept labels go, nothing else.
        #expect(SimServices.write(udid: Roots.udid, off: ["widgets"], paths: roots.paths) == .written)
        #expect(Set(try roots.read().keys) == ["com.apple.PosterBoard", "com.apple.contacts.postersyncd"])
        // Nothing off and no file: none is created.
        roots.remove()
        try FileManager.default.createDirectory(at: roots.paths.launchdRoot, withIntermediateDirectories: true)
        try roots.setState(1)
        #expect(SimServices.write(udid: Roots.udid, off: [], paths: roots.paths) == .unchanged)
        #expect(!FileManager.default.fileExists(atPath: roots.file.path))
    }

    @Test func coreSimulatorsEntriesSurviveAWrite() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setState(1)
        try FileManager.default.createDirectory(at: roots.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let theirs = Dictionary(uniqueKeysWithValues: Self.coreSimulatorLabels.map { ($0, false) })
        try PropertyListSerialization.data(fromPropertyList: theirs, format: .xml, options: 0).write(to: roots.file)
        #expect(SimServices.write(udid: Roots.udid, off: SlotsSimServices.defaultOff, paths: roots.paths) == .written)
        let written = try roots.read()
        for label in Self.coreSimulatorLabels { #expect(written[label] as? Bool == false) }
        #expect(written["com.apple.chronod"] as? Bool == true)
    }

    @Test func aBootedOrUnknownDeviceIsNotWritten() throws {
        let roots = try Roots()
        defer { roots.remove() }
        #expect(SimServices.deviceState(udid: Roots.udid, paths: roots.paths) == .unknown)
        #expect(SimServices.write(udid: Roots.udid, off: ["widgets"], paths: roots.paths) == .notShutDown)
        try roots.setState(3)
        #expect(SimServices.deviceState(udid: Roots.udid, paths: roots.paths) == .booted)
        #expect(SimServices.write(udid: Roots.udid, off: ["widgets"], paths: roots.paths) == .notShutDown)
        try roots.setState(2)
        #expect(SimServices.deviceState(udid: Roots.udid, paths: roots.paths) == .unknown)
        #expect(!FileManager.default.fileExists(atPath: roots.file.path))
    }

    @Test(arguments: ["not a plist", #"<?xml version="1.0"?><plist version="1.0"><array><string>x</string></array></plist>"#, "big"])
    func aHostileFileIsRebuilt(_ contents: String) throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setState(1)
        try FileManager.default.createDirectory(at: roots.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = contents == "big" ? Data(repeating: 0x41, count: 300 * 1024) : Data(contents.utf8)
        try data.write(to: roots.file)
        #expect(SimServices.write(udid: Roots.udid, off: ["widgets"], paths: roots.paths) == .written)
        #expect(Set(try roots.read().keys) == ["com.apple.PosterBoard", "com.apple.contacts.postersyncd"])
    }

    @Test func aFolderThatIsNotOursOrABadUDIDIsRefused() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setState(1)
        let elsewhere = roots.dir.appending(path: "elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: roots.file.deletingLastPathComponent(), withDestinationURL: elsewhere)
        guard case .failed = SimServices.write(udid: Roots.udid, off: ["widgets"], paths: roots.paths) else {
            Issue.record("a symlinked folder was written through")
            return
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
        #expect(SimServices.write(udid: "../../etc", off: ["widgets"], paths: roots.paths) == .notShutDown)
        #expect(SimServices.deviceState(udid: "../../etc", paths: roots.paths) == .unknown)
    }

    @Test func aMissingLaunchdRootOrAnUnwritableFolderFailsTheWrite() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setState(1)
        let missing = SimServices.Paths(launchdRoot: roots.dir.appending(path: "no/such"), devicesRoot: roots.paths.devicesRoot)
        guard case .failed(let why) = SimServices.write(udid: Roots.udid, off: ["widgets"], paths: missing) else {
            Issue.record("wrote under a missing root")
            return
        }
        #expect(why.hasPrefix("mkdir "))
        let folder = roots.file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        chmod(folder.path, 0o500)
        defer { chmod(folder.path, 0o700) }
        guard case .failed(let reason) = SimServices.write(udid: Roots.udid, off: ["widgets"], paths: roots.paths) else {
            Issue.record("wrote into a read-only folder")
            return
        }
        #expect(reason.hasPrefix("write "))
    }

    // MARK: services

    func context(_ roots: Roots) -> SimAPI.Context {
        SimAPI.Context(store: SlotStore(root: roots.dir.appending(path: "store")), xcrun: "/usr/bin/false", defaultPrefix: "ptr-", servicePaths: roots.paths)
    }

    @Test func servicesOfAnUnregisteredSimulatorIsAnError() throws {
        let roots = try Roots()
        defer { roots.remove() }
        guard case .failure(let error) = SimAPI.services(SimAPI.ServicesRequest(udid: Roots.udid), context: context(roots)) else {
            Issue.record("an unregistered udid answered")
            return
        }
        #expect(error.code == .failed && error.message.contains("is not registered"))
    }

    @Test func anUnwritableRegistryIsARegistryError() throws {
        let roots = try Roots()
        defer { roots.remove() }
        // The registry's lock path is a folder: no lock, no write.
        try FileManager.default.createDirectory(at: roots.dir.appending(path: "store/.sims.lock"), withIntermediateDirectories: true)
        let request = SimAPI.ServicesRequest(udid: Roots.udid, change: .set(["pim": true]))
        guard case .failure(let error) = SimAPI.services(request, context: context(roots)) else {
            Issue.record("set without a registry")
            return
        }
        #expect(error.code == .registry)
    }

    // MARK: drift

    @Test func printDisabledIsParsedAndComparedWithTheOffList() {
        let text = """
            \tdisabled services = {
            \t\t"com.apple.companionappd" => enabled
            \t\t"com.apple.PosterBoard" => disabled
            \t\t"com.apple.chronod" => disabled
            \t\tgarbage line
            \t\t"com.apple.odd" => maybe
            \t}
            """
        let reported = SimServices.parsePrintDisabled(text)
        #expect(reported == ["com.apple.companionappd": false, "com.apple.PosterBoard": true, "com.apple.chronod": true])
        #expect(SimServices.notApplied(off: ["widgets", "widgets.widgetkit"], reported: reported) == ["com.apple.contacts.postersyncd"])
        #expect(SimServices.notApplied(off: [], reported: reported).isEmpty)
    }

    @Test func runtimeLabelsComeFromItsLaunchdJobsUnderEveryRoot() throws {
        let roots = try Roots()
        defer { roots.remove() }
        func job(_ root: String, _ kind: String, _ label: String) throws {
            let folder = roots.dir.appending(path: "\(root)/System/Library/\(kind)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["Label": label], format: .xml, options: 0)
                .write(to: folder.appending(path: "\(label).plist"))
        }
        try job("a", "LaunchDaemons", "com.apple.chronod")
        try job("a", "LaunchAngels", "com.apple.PosterBoard")
        try job("b", "LaunchAgents", "com.apple.cloudd.sync")
        try Data("junk".utf8).write(to: roots.dir.appending(path: "a/System/Library/LaunchDaemons/bad.plist"))
        let labels = try #require(SimServices.runtimeLabels(roots: [roots.dir.appending(path: "a").path, roots.dir.appending(path: "b").path]))
        #expect(labels == ["com.apple.chronod", "com.apple.PosterBoard", "com.apple.cloudd.sync"])
        let drift = SimServices.drift(runtimeLabels: labels)
        #expect(!drift.contains("com.apple.chronod") && drift.contains("com.apple.bird"))
        #expect(drift == drift.sorted() && drift.count == SlotsSimServices.allLabels.count - 3)
        #expect(SimServices.runtimeLabels(roots: [roots.dir.appending(path: "missing").path]) == nil)
    }

    // MARK: live start (#1363)

    /// `bootstrap` takes the host path into the runtime root (the path inside the simulator fails for a job with a
    /// `UserName`); a `PostLogOutSync` agent never loads in one, not even at boot.
    @Test func runtimeJobsKnowTheirPathInsideTheSimulatorAndWhetherTheyLoad() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let daemons = roots.dir.appending(path: "a/System/Library/LaunchDaemons")
        let agents = roots.dir.appending(path: "a/System/Library/LaunchAgents")
        try FileManager.default.createDirectory(at: daemons, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.apple.cloudd"], format: .xml, options: 0)
            .write(to: daemons.appending(path: "cloudd-file.plist"))
        try PropertyListSerialization.data(
            fromPropertyList: ["Label": "com.apple.cloudd.sync", "LimitLoadToSessionType": "PostLogOutSync"], format: .binary, options: 0)
            .write(to: agents.appending(path: "com.apple.cloudd.sync.plist"))
        let root = roots.dir.appending(path: "a").path
        let jobs = try #require(SimServices.runtimeJobs(roots: [root]))
        #expect(jobs["com.apple.cloudd"] == SimServices.RuntimeJob(path: root + "/System/Library/LaunchDaemons/cloudd-file.plist", loads: true))
        #expect(jobs["com.apple.cloudd.sync"]
            == SimServices.RuntimeJob(path: root + "/System/Library/LaunchAgents/com.apple.cloudd.sync.plist", loads: false))
    }

    /// Fake `launchctl` inside a device: `loaded` answers `print`, `bootstrap` loads unless it fails, `enable` fails for
    /// `enableFails`.
    final class FakeLaunchctl: @unchecked Sendable {
        var loaded: Set<String> = []
        var bootstrapFails: Set<String> = []
        var enableFails: Set<String> = []
        var calls: [String] = []

        func run(_ args: [String]) -> Bool {
            calls.append(args.joined(separator: " "))
            let target = args.last.map { $0.replacing("system/", with: "") } ?? ""
            switch args.first {
            case "print": return loaded.contains(target)
            case "enable": return !enableFails.contains(target)
            case "bootstrap":
                let label = URL(fileURLWithPath: target).deletingPathExtension().lastPathComponent
                guard !bootstrapFails.contains(label) else { return false }
                loaded.insert(label)
                return true
            default: return false
            }
        }
    }

    @Test func startingLiveEnablesBootstrapsAndReportsWhatLoaded() {
        let jobs: [String: SimServices.RuntimeJob] = [
            "a.daemon": .init(path: "/System/Library/LaunchDaemons/a.daemon.plist", loads: true),
            "b.daemon": .init(path: "/System/Library/LaunchDaemons/b.daemon.plist", loads: true),
            "c.loaded": .init(path: "/System/Library/LaunchDaemons/c.loaded.plist", loads: true),
            "d.refused": .init(path: "/System/Library/LaunchDaemons/d.refused.plist", loads: true),
            "e.sync": .init(path: "/System/Library/LaunchAgents/e.sync.plist", loads: false),
        ]
        let launchctl = FakeLaunchctl()
        launchctl.loaded = ["c.loaded"]
        launchctl.bootstrapFails = ["b.daemon"]
        launchctl.enableFails = ["d.refused"]
        let result = SimServices.startLive(
            labels: ["e.sync", "d.refused", "c.loaded", "b.daemon", "a.daemon", "z.missing"], jobs: jobs, launchctl: launchctl.run)
        #expect(result.started == ["a.daemon", "c.loaded"])
        #expect(result.startsAtNextBoot == ["b.daemon", "d.refused"])
        // Every label launchd now has `false` for (its file entry is ours to undo); a missing job is never asked.
        #expect(result.enabled == ["a.daemon", "b.daemon", "e.sync"])
        #expect(launchctl.calls.contains("bootstrap system /System/Library/LaunchDaemons/a.daemon.plist"))
        #expect(!launchctl.calls.contains { $0.contains("z.missing") || $0.contains("bootstrap system /System/Library/LaunchAgents/e.sync") })
        #expect(!launchctl.calls.contains("enable system/c.loaded"))
    }

    /// Past its time budget nothing more starts live: the rest waits for the next boot (a change keeping every group on
    /// would otherwise hold its request for minutes).
    @Test func startingLiveStopsAtItsBudget() {
        let jobs: [String: SimServices.RuntimeJob] = [
            "a.daemon": .init(path: "/a.daemon.plist", loads: true), "b.daemon": .init(path: "/b.daemon.plist", loads: true),
            "c.sync": .init(path: "/c.sync.plist", loads: false),
        ]
        let launchctl = FakeLaunchctl()
        var asked = 0
        let result = SimServices.startLive(labels: ["a.daemon", "b.daemon", "c.sync"], jobs: jobs, launchctl: launchctl.run) {
            asked += 1
            return asked > 1
        }
        #expect(result.started == ["a.daemon"] && result.startsAtNextBoot == ["b.daemon"] && result.enabled == ["a.daemon"])
        #expect(!launchctl.calls.contains { $0.contains("b.daemon") || $0.contains("c.sync") })
    }

    /// `LimitLoadToSessionType` may be a list: a job limited to `PostLogOutSync` alone never loads.
    @Test func aSessionTypeListOfOnlyPostLogOutSyncNeverLoads() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let agents = roots.dir.appending(path: "a/System/Library/LaunchAgents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        for (label, sessions) in [("x.sync", ["PostLogOutSync"]), ("y.aqua", ["Aqua", "PostLogOutSync"])] {
            try PropertyListSerialization.data(fromPropertyList: ["Label": label, "LimitLoadToSessionType": sessions], format: .xml, options: 0)
                .write(to: agents.appending(path: "\(label).plist"))
        }
        let jobs = try #require(SimServices.runtimeJobs(roots: [roots.dir.appending(path: "a").path]))
        #expect(jobs["x.sync"]?.loads == false && jobs["y.aqua"]?.loads == true)
    }

    /// launchd writes `false` for a label `launchctl enable` turned on: ours to set back, or to drop when kept.
    @Test func aFalseLaunchdWroteForALabelWeStartedIsOurs() {
        let existing: [String: Any] = ["com.apple.cloudd": false, "com.apple.bird": false, "com.apple.companionappd": false]
        let off = SimServices.merged(existing, disabling: ["com.apple.cloudd", "com.apple.bird"], live: ["com.apple.cloudd"])
        #expect(off["com.apple.cloudd"] as? Bool == true)
        // Not one we started: never ours.
        #expect(off["com.apple.bird"] as? Bool == false && off["com.apple.companionappd"] as? Bool == false)
        let kept = SimServices.merged(existing, disabling: [], live: ["com.apple.cloudd", "com.apple.companionappd"])
        #expect(kept["com.apple.cloudd"] == nil)
        // Outside the table: never ours.
        #expect(kept["com.apple.companionappd"] as? Bool == false)
    }

    @Test func aWriteWhileShutDownUndoesTheLiveStartsFalse() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setState(1)
        try FileManager.default.createDirectory(at: roots.file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.cloudd": false], format: .xml, options: 0).write(to: roots.file)
        #expect(SimServices.write(udid: Roots.udid, off: SlotsSimServices.defaultOff, live: ["com.apple.cloudd"], paths: roots.paths) == .written)
        #expect(try roots.read()["com.apple.cloudd"] as? Bool == true)
        #expect(SimServices.matches(udid: Roots.udid, off: SlotsSimServices.defaultOff, live: ["com.apple.cloudd"], paths: roots.paths))
    }

    // MARK: registry

    @Test func anOlderEntryWithoutTheFieldReadsAsTheDefaults() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let store = SlotStore(root: roots.dir.appending(path: "store"))
        try FileManager.default.createDirectory(at: store.root, withIntermediateDirectories: true)
        try Data("""
            [{"udid":"OLD","worktree":"/w","registeredAt":"2026-01-01T00:00:00Z","name":"ptr-a"},
             {"udid":"NEW","worktree":"/w","registeredAt":"2026-01-01T00:00:00Z","name":"ptr-b","servicesOff":["icloud"]}]
            """.utf8).write(to: store.root.appending(path: "sims.json"))
        let entries = try store.sims.entries()
        #expect(entries.map(\.udid) == ["OLD", "NEW"])
        #expect(entries[0].servicesOff == nil && SimServices.off(entries[0]) == SlotsSimServices.defaultOff)
        #expect(entries[1].servicesOff == ["icloud"] && SimServices.off(entries[1]) == ["icloud"])
    }

    @Test func theOffListIsSetKeptAcrossARegisterAndCleared() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        #expect(try sims.setServices(udid: "U", off: ["pim"]) == false)
        try sims.register(udid: "U", worktree: "/w", name: "ptr-a")
        #expect(try sims.setServices(udid: "U", off: ["pim"]))
        try sims.register(udid: "U", worktree: "/w", name: "ptr-a")
        #expect(try sims.entries().first?.servicesOff == ["pim"])
        try sims.setServices(udid: "U", off: nil)
        #expect(try sims.entries().first?.servicesOff == nil)
    }

    // MARK: per checkout (#1517, ADR 0059)

    @Test func aCheckoutsListIsStoredClearedAndDroppedOnceItsFolderIsGone() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        #expect(sims.checkoutServices().isEmpty)
        let all: Set<String> = ["/a", "/b", "/Volumes/Disk/c"]
        func set(_ worktree: String, _ off: [String]?, present: Set<String>) throws {
            try sims.setCheckoutServices(worktree: worktree, off: off, isDirectory: { present.contains($0) })
        }
        try set("/a", ["pim"], present: all)
        try set("/b", [], present: all)
        try set("/Volumes/Disk/c", ["siri"], present: all.union(["/Volumes/Disk"]))
        #expect(sims.checkoutServices() == ["/a": ["pim"], "/b": [], "/Volumes/Disk/c": ["siri"]])
        // `/b` is gone; the disk of `c` is only unmounted.
        try set("/a", ["health"], present: ["/a"])
        #expect(sims.checkoutServices() == ["/a": ["health"], "/Volumes/Disk/c": ["siri"]])
        try set("/a", nil, present: ["/a"])
        #expect(sims.checkoutServices() == ["/Volumes/Disk/c": ["siri"]])
    }

    /// Hostile or newer files: bad entries read as not stored, good ones stay, and the next write works.
    @Test func anUnreadableCheckoutsFileReadsAsNothingStored() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        try sims.setCheckoutServices(worktree: "/a", off: ["pim"], isDirectory: { _ in true })
        let file = roots.dir.appending(path: "store/sim-checkouts.json")
        for bad in ["", "[1,2]", #"{"checkouts":[1]}"#, "{}"] {
            try Data(bad.utf8).write(to: file)
            #expect(sims.checkoutServices().isEmpty, Comment(rawValue: bad))
        }
        try Data(#"{"future":1,"checkouts":{"/a":{"off":["pim"],"new":true},"/b":{"off":"x"},"/c":7}}"#.utf8).write(to: file)
        #expect(sims.checkoutServices() == ["/a": ["pim"]])
        try sims.setCheckoutServices(worktree: "/d", off: ["siri"], isDirectory: { _ in true })
        #expect(sims.checkoutServices() == ["/a": ["pim"], "/d": ["siri"]])
    }

    @Test func checkoutsWrittenAtOnceAllStay() async throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        let queue = DispatchQueue(label: "writers", attributes: .concurrent)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0..<12 {
                group.addTask {
                    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
                        queue.async {
                            done.resume(with: Result { try sims.setCheckoutServices(worktree: "/w\(index)", off: ["pim"], isDirectory: { _ in true }) })
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(sims.checkoutServices().count == 12)
    }

    /// Only a device new to the registry takes its checkout's list; one already there keeps its own.
    @Test func aNewlyRegisteredSimulatorTakesItsCheckoutsList() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        try sims.register(udid: "OLD", worktree: "/a", name: "ptr-a")
        try sims.setCheckoutServices(worktree: "/a", off: ["pim"], isDirectory: { _ in true })
        try sims.register(udid: "OLD", worktree: "/a", name: "ptr-a")
        try sims.register(udid: "NEW", worktree: "/a", name: "ptr-b")
        try sims.register(udid: "OTHER", worktree: "/b", name: "ptr-c")
        #expect(try sims.entries().map(\.servicesOff) == [nil, ["pim"], nil])
    }

    /// The daemon sends every open checkout's list at each start: the defaults with nothing stored create no store.
    @Test func theDefaultsWithNothingStoredWriteNothing() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let root = roots.dir.appending(path: "store")
        let sims = SlotStore(root: root).sims
        try sims.setCheckoutServices(worktree: "/a", off: nil, isDirectory: { _ in true })
        #expect(!FileManager.default.fileExists(atPath: root.path))
        try sims.setCheckoutServices(worktree: "/a", off: ["pim"], isDirectory: { _ in true })
        try sims.setCheckoutServices(worktree: "/a", off: nil, isDirectory: { _ in true })
        #expect(sims.checkoutServices().isEmpty)
    }

    @Test func anUnwritableStoreAnswersAnErrorToACheckoutsList() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let store = roots.dir.appending(path: "store")
        try Data().write(to: store)
        let context = SimAPI.Context(store: SlotStore(root: store), xcrun: "/usr/bin/false", servicePaths: roots.paths)
        let result = SimAPI.checkoutServices(.init(worktree: roots.dir.path, change: .set(["pim": true])), context: context)
        guard case .failure(let error) = result else {
            Issue.record("stored in a file")
            return
        }
        #expect(error.code == .registry)
    }

    /// A deleted checkout's simulator another one adopts (`SimEnsure.plan`) follows its new checkout.
    @Test func anAdoptedSimulatorTakesItsNewCheckoutsList() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        try sims.setCheckoutServices(worktree: "/gone", off: ["pim"], isDirectory: { _ in true })
        try sims.register(udid: "A", worktree: "/gone", name: "ptr-a")
        try sims.setCheckoutServices(worktree: "/new", off: ["siri"], isDirectory: { _ in true })
        try sims.register(udid: "A", worktree: "/new", name: "ptr-a")
        #expect(try sims.entries().map(\.servicesOff) == [["siri"]])
        try sims.register(udid: "A", worktree: "/none", name: "ptr-a")
        #expect(try sims.entries().map(\.servicesOff) == [nil])
    }

    @Test func driftIsRecordedOncePerRuntime() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let sims = SlotStore(root: roots.dir.appending(path: "store")).sims
        #expect(sims.serviceDrift().isEmpty)
        #expect(try sims.recordServiceDrift(runtime: "rt-27", missing: ["com.apple.x"]))
        #expect(try sims.recordServiceDrift(runtime: "rt-27", missing: ["com.apple.y"]) == false)
        #expect(try sims.recordServiceDrift(runtime: "rt-28", missing: []))
        #expect(sims.serviceDrift() == ["rt-27": ["com.apple.x"], "rt-28": []])
        // A hostile file reads as nothing recorded.
        try Data("[1,2]".utf8).write(to: roots.dir.appending(path: "store/sim-services.json"))
        #expect(sims.serviceDrift().isEmpty)
    }
}
