import Darwin
import Foundation
import Synchronization
import Slots
import SlotsClient
import Testing

/// Parallel-testing clones (#1361): xcodebuild runs workers on `Clone N of <device>` in its own device set; each clone of
/// a slimmed private simulator gets the source's off-list before its first boot, and its launchd folder goes when the
/// clone does. Temp launchd and clone roots.
@Suite(.timeLimit(.minutes(1))) struct SimClonesTests {
    static let source = SimClones.Source(name: "ptr-percolator-ptr-08-iPhone 17 Pro", off: SlotsSimServices.defaultOff)
    static let cloneUDID = "8A2B6A6A-03A3-4EE9-8952-5E62E4574B60"
    static let otherUDID = "E0C6C370-6C77-4E88-B7C7-23295C585610"

    struct Roots {
        let dir: URL
        let paths: SimServices.Paths

        init(createClones: Bool = true) throws {
            dir = FileManager.default.temporaryDirectory.appending(path: "xcslot-clones-\(UUID().uuidString)")
            paths = SimServices.Paths(launchdRoot: dir.appending(path: "tmp"), devicesRoot: dir.appending(path: "XCTestDevices"))
            try FileManager.default.createDirectory(at: paths.launchdRoot, withIntermediateDirectories: true)
            if createClones { try FileManager.default.createDirectory(at: paths.devicesRoot, withIntermediateDirectories: true) }
        }

        func folder(_ udid: String) -> URL { paths.devicesRoot.appending(path: udid) }

        /// A clone folder with no `device.plist` yet (CoreSimulator writes it ~40 ms after the folder).
        func makeFolder(_ udid: String) throws {
            try FileManager.default.createDirectory(at: folder(udid), withIntermediateDirectories: true)
        }

        func setDevice(_ udid: String, name: String, state: Int) throws {
            try makeFolder(udid)
            let plist: [String: Any] = ["state": state, "UDID": udid, "name": name]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
                .write(to: folder(udid).appending(path: "device.plist"))
        }

        func disabled(_ udid: String) -> [String: Any]? {
            guard let data = try? Data(contentsOf: paths.disabledPlist(udid: udid)) else { return nil }
            return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        }

        func launchdFolderExists(_ udid: String) -> Bool {
            FileManager.default.fileExists(atPath: paths.disabledPlist(udid: udid).deletingLastPathComponent().path)
        }

        func remove() { try? FileManager.default.removeItem(at: dir) }
    }

    static var slimmedLabels: Set<String> { SlotsSimServices.disabledLabels(off: source.off) }

    // MARK: gate

    @Test func onlyATestRunAskingForParallelTestingMayClone() {
        #expect(SimClones.mayClone(["xcodebuild", "test", "-scheme", "A", "-parallel-testing-enabled", "YES"]))
        #expect(SimClones.mayClone(["xcodebuild", "-parallel-testing-enabled", "yes", "test-without-building"]))
        #expect(SimClones.mayClone(["xcodebuild", "test", "-parallel-testing-worker-count", "2"]))
        #expect(SimClones.mayClone(["xcodebuild", "test-without-building", "-maximum-parallel-testing-workers", "4"]))
        #expect(SimClones.mayClone(["xcrun", "xcodebuild", "test", "-parallel-testing-enabled", "YES"]))
        // Turned off, even with a worker count.
        #expect(!SimClones.mayClone(["xcodebuild", "test", "-parallel-testing-enabled", "NO", "-parallel-testing-worker-count", "2"]))
        // Not a test action, or no flag (a scheme's setting is not read).
        #expect(!SimClones.mayClone(["xcodebuild", "build-for-testing", "-parallel-testing-enabled", "YES"]))
        #expect(!SimClones.mayClone(["xcodebuild", "test", "-scheme", "A"]))
        #expect(!SimClones.mayClone(["swift", "test", "--parallel"]))
        // A flag's value is never an action.
        #expect(!SimClones.mayClone(["xcodebuild", "-scheme", "test", "build", "-parallel-testing-enabled", "YES"]))
    }

    @Test func aCloneNamesItsSource() {
        #expect(SlotsSimClones.sourceName(cloneName: "Clone 1 of ptr-percolator-ptr-08-iPhone 17 Pro") == "ptr-percolator-ptr-08-iPhone 17 Pro")
        #expect(SlotsSimClones.sourceName(cloneName: "Clone 12 of A of B") == "A of B")
        #expect(SlotsSimClones.sourceName(cloneName: "Clone of A") == nil)
        #expect(SlotsSimClones.sourceName(cloneName: "Clone x of A") == nil)
        #expect(SlotsSimClones.sourceName(cloneName: "Clone 1 of ") == nil)
        #expect(SlotsSimClones.sourceName(cloneName: "iPhone 17 Pro") == nil)
    }

    @Test func theCloneRootIsXcodesTestDeviceSetUnlessOverridden() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        #expect(SimClones.paths(environment: [:]).devicesRoot.path == home.appending(path: "Library/Developer/XCTestDevices").path)
        #expect(SimClones.paths(environment: [:]).launchdRoot.path == "/private/var/tmp")
        let paths = SimClones.paths(environment: [SimClones.rootVariable: "/x/clones", SimServices.launchdRootVariable: "/x/tmp"])
        #expect(paths.devicesRoot.path == "/x/clones" && paths.launchdRoot.path == "/x/tmp")
    }

    // MARK: tracker

    @Test func aShutDownCloneOfASourceGetsTheSourcesOffList() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        #expect(tracker.scan() == [.slimmed(name: "Clone 1 of \(Self.source.name)")])
        let written = try #require(roots.disabled(Self.cloneUDID))
        #expect(Set(written.keys) == Self.slimmedLabels)
        #expect(tracker.written == [Self.cloneUDID])
        // Seen once: a later scan reports nothing.
        #expect(tracker.scan().isEmpty)
    }

    @Test func theSourcesOwnListIsUsedNotTheDefaults() throws {
        let roots = try Roots()
        defer { roots.remove() }
        let narrow = SimClones.Source(name: "ptr-a-iPad", off: ["widgets"])
        try roots.setDevice(Self.cloneUDID, name: "Clone 2 of ptr-a-iPad", state: 1)
        var tracker = SimClones.Tracker(sources: [Self.source, narrow], paths: roots.paths)
        #expect(tracker.scan() == [.slimmed(name: "Clone 2 of ptr-a-iPad")])
        #expect(Set(try #require(roots.disabled(Self.cloneUDID)).keys) == SlotsSimServices.disabledLabels(off: ["widgets"]))
    }

    @Test func otherDevicesAndTheirClonesAreNeverTouched() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of iPhone 17 Pro", state: 1)
        try roots.setDevice(Self.otherUDID, name: "My iPhone", state: 1)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        #expect(tracker.scan().isEmpty)
        #expect(!roots.launchdFolderExists(Self.cloneUDID) && !roots.launchdFolderExists(Self.otherUDID))
        #expect(tracker.written.isEmpty && !tracker.pending)
    }

    @Test func aCloneSeenAlreadyBootedIsReportedOnceAndNotWritten() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 3)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        #expect(tracker.scan() == [.missed(name: "Clone 1 of \(Self.source.name)", udid: Self.cloneUDID)])
        #expect(roots.disabled(Self.cloneUDID) == nil)
        #expect(tracker.scan().isEmpty)
    }

    @Test func aFolderWithoutItsPlistYetStaysPendingUntilItAppears() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.makeFolder(Self.cloneUDID)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        #expect(tracker.scan().isEmpty)
        #expect(tracker.pending)
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        #expect(tracker.scan() == [.slimmed(name: "Clone 1 of \(Self.source.name)")])
        #expect(!tracker.pending)
    }

    @Test func coreSimulatorsEntriesInACloneFileSurvive() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        let file = roots.paths.disabledPlist(udid: Self.cloneUDID)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["com.apple.companionappd": false], format: .xml, options: 0).write(to: file)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        _ = tracker.scan()
        let written = try #require(roots.disabled(Self.cloneUDID))
        #expect(written["com.apple.companionappd"] as? Bool == false && written["com.apple.chronod"] as? Bool == true)
    }

    @Test func noCloneRootAndNoSourcesScanToNothing() throws {
        let roots = try Roots(createClones: false)
        defer { roots.remove() }
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        #expect(tracker.scan().isEmpty && !tracker.pending)
        try FileManager.default.createDirectory(at: roots.paths.devicesRoot, withIntermediateDirectories: true)
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        var none = SimClones.Tracker(sources: [], paths: roots.paths)
        #expect(none.scan().isEmpty && roots.disabled(Self.cloneUDID) == nil)
    }

    // MARK: leftovers

    @Test func aGoneClonesLaunchdFolderIsRemovedOnlyIfWeWroteIt() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        _ = tracker.scan()
        // CoreSimulator's own leftover for a clone this run didn't write.
        let foreign = roots.paths.disabledPlist(udid: Self.otherUDID).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: true)
        // Still there: kept.
        #expect(tracker.removeLeftovers().isEmpty)
        #expect(roots.launchdFolderExists(Self.cloneUDID))
        // xcodebuild deleted the clone: its launchd folder (log included) goes.
        try "log".write(to: foreign.deletingLastPathComponent().appending(path: "com.apple.CoreSimulator.SimDevice.\(Self.cloneUDID)/launchd.log"), atomically: false, encoding: .utf8)
        try FileManager.default.removeItem(at: roots.folder(Self.cloneUDID))
        #expect(tracker.removeLeftovers() == [Self.cloneUDID])
        #expect(!roots.launchdFolderExists(Self.cloneUDID))
        #expect(FileManager.default.fileExists(atPath: foreign.path))
    }

    @Test func aLeftoverThatIsASymlinkIsNeverFollowed() throws {
        let roots = try Roots()
        defer { roots.remove() }
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        var tracker = SimClones.Tracker(sources: [Self.source], paths: roots.paths)
        _ = tracker.scan()
        let folder = roots.paths.disabledPlist(udid: Self.cloneUDID).deletingLastPathComponent()
        let target = roots.dir.appending(path: "keep")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.removeItem(at: folder)
        try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: target)
        try FileManager.default.removeItem(at: roots.folder(Self.cloneUDID))
        #expect(tracker.removeLeftovers().isEmpty)
        #expect(FileManager.default.fileExists(atPath: target.path))
    }

    // MARK: watch

    @Test func theWatchSlimsACloneCreatedWhileItRunsAndCleansUpAfter() async throws {
        let roots = try Roots()
        defer { roots.remove() }
        let notes = NoteBox()
        let watch = SimCloneWatch(sources: [Self.source], paths: roots.paths, note: { notes.append($0) })
        watch.start()
        // As CoreSimulator does: the folder, then its plist.
        try roots.makeFolder(Self.cloneUDID)
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 1)
        #expect(await waitFor { roots.disabled(Self.cloneUDID) != nil })
        try FileManager.default.removeItem(at: roots.folder(Self.cloneUDID))
        watch.stop()
        #expect(!roots.launchdFolderExists(Self.cloneUDID))
        #expect(notes.lines.isEmpty)
    }

    @Test func theWatchCreatesAMissingCloneRootAndNotesAMissedClone() async throws {
        let roots = try Roots(createClones: false)
        defer { roots.remove() }
        let notes = NoteBox()
        let watch = SimCloneWatch(sources: [Self.source], paths: roots.paths, note: { notes.append($0) })
        watch.start()
        #expect(FileManager.default.fileExists(atPath: roots.paths.devicesRoot.path))
        try roots.setDevice(Self.cloneUDID, name: "Clone 1 of \(Self.source.name)", state: 3)
        #expect(await waitFor { !notes.lines.isEmpty })
        watch.stop()
        #expect(notes.lines == ["Clone 1 of \(Self.source.name) (\(Self.cloneUDID)) booted before it could be slimmed"])
        // Stopping twice is harmless.
        watch.stop()
    }
}

private final class NoteBox: Sendable {
    private let state = Mutex<[String]>([])
    func append(_ line: String) { state.withLock { $0.append(line) } }
    var lines: [String] { state.withLock { $0 } }
}
