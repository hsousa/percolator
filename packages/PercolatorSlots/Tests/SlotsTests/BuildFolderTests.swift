import Foundation
@testable import Slots
import Testing

/// One build per build folder (#815): xcodebuild fails a second build on a DerivedData folder ("database is locked"), so
/// a ticket whose `buildFolder` a running ticket holds (or a waiter ahead of it will take) waits without taking budget.
@Suite(.timeLimit(.minutes(1)))
struct BuildFolderTests {
    static let now = AdmissionTests.now
    static let folder = "/dd/Percolator-abc"

    static func ticket(
        _ seq: UInt64, weight: Int = 1, folder: String? = BuildFolderTests.folder, admitted: Double? = nil, waited: Double? = nil
    ) -> Ticket {
        var ticket = AdmissionTests.ticket(seq, weight: weight, admitted: admitted, waited: waited)
        ticket.buildFolder = folder
        return ticket
    }

    static func decide(_ own: Ticket, _ live: [Ticket], budget: Int, memory: MemoryPressure = .normal) -> AdmissionResult {
        Admission.decide(own: own, live: live, budget: budget, priority: nil, now: now, memory: memory)
    }

    // MARK: Admission

    @Test func sameFolderWaitsForTheRunningHolderWithBudgetToSpare() {
        let holder = Self.ticket(1, admitted: -60), own = Self.ticket(2)
        #expect(Self.decide(own, [holder, own], budget: 4) == .waitingForFolder(folder: Self.folder, holder: holder))
        // The folder wins over the memory gate: memory freeing would not admit it.
        #expect(Self.decide(own, [holder, own], budget: 4, memory: .warn) == .waitingForFolder(folder: Self.folder, holder: holder))
    }

    @Test func differentOrUnknownFoldersAreUnaffected() {
        let holder = Self.ticket(1, admitted: -60)
        let other = Self.ticket(2, folder: "/dd/Other-xyz"), unknown = Self.ticket(3, folder: nil)
        #expect(Self.decide(other, [holder, other, unknown], budget: 4) == .admitted)
        #expect(Self.decide(unknown, [holder, other, unknown], budget: 4) == .admitted)
        // A holder with no folder never blocks a ticket that has one.
        let blind = Self.ticket(1, folder: nil, admitted: -60), own = Self.ticket(2)
        #expect(Self.decide(own, [blind, own], budget: 4) == .admitted)
    }

    @Test func admittedOnceTheHolderIsGone() {
        // Exited, yielded or killed: the sweep drops its ticket from `live`.
        let own = Self.ticket(2)
        #expect(Self.decide(own, [own], budget: 1) == .admitted)
    }

    @Test func aFolderBlockedWaiterTakesNoBudget() {
        // Budget 2, one running: the folder-blocked head would take the last unit; it must not, so the ticket behind runs.
        let holder = Self.ticket(1, admitted: -60), blocked = Self.ticket(2), behind = Self.ticket(3, folder: "/dd/Other-xyz")
        let live = [holder, blocked, behind]
        #expect(Self.decide(behind, live, budget: 2) == .admitted)
        // Even when it has waited past the aging threshold: freed budget would not admit it.
        let aged = Self.ticket(2, waited: Admission.agingThreshold + 1)
        #expect(Self.decide(behind, [holder, aged, behind], budget: 2) == .admitted)
    }

    @Test func twoWaitersOnOneFolderAdmitOnlyTheFirstInLine() {
        let first = Self.ticket(1), second = Self.ticket(2)
        let live = [first, second]
        #expect(Self.decide(first, live, budget: 4) == .admitted)
        #expect(Self.decide(second, live, budget: 4) == .waitingForFolder(folder: Self.folder, holder: first))
    }

    @Test func aWaiterAheadThatDoesNotFitReservesNoFolder() {
        // Budget 2, a weight-2 head on the shared folder can't run beside the weight-1 holder of another folder, so the
        // second ticket on that folder is not kept out by it.
        let running = Self.ticket(1, folder: "/dd/Other-xyz", admitted: -60)
        let big = Self.ticket(2, weight: 2), small = Self.ticket(3)
        #expect(Self.decide(small, [running, big, small], budget: 2) == .admitted)
    }

    // MARK: Snapshot

    @Test func snapshotNamesTheFolderHold() {
        let holder = Self.ticket(1, admitted: -60), own = Self.ticket(2), free = Self.ticket(3, folder: nil)
        let pool = StoreSnapshot.Pool(name: "xcode", budget: 3, running: [holder], waiting: [own, free], memory: .warn)
        #expect(pool.folderHold(own, now: Self.now) == holder)
        #expect(pool.folderHold(free, now: Self.now) == nil)
        // Held by its folder, not by memory.
        #expect(pool.memoryHold(own, now: Self.now) == nil)
        #expect(pool.memoryHold(free, now: Self.now) == .warn)
        let line = StoreSnapshot.Pool(name: "xcode", budget: 3, running: [], waiting: [Self.ticket(4), Self.ticket(5)])
        #expect(line.folderHold(line.waiting[1], now: Self.now) == line.waiting[0])
        #expect(line.folderHold(line.waiting[0], now: Self.now) == nil)
    }

    // MARK: Wait line

    @Test func waitLineNamesTheFolderAndItsHolder() {
        var holder = Self.ticket(1, admitted: -70)
        holder.label = "build"
        #expect(WaitMessage.render(pool: "xcode", result: .waitingForFolder(folder: Self.folder, holder: holder), now: Self.now)
            == #"xcslot: waiting: /dd/Percolator-abc in use by p/main "build" 1m [1]"#)
        let ahead = Self.ticket(2, waited: 130)
        #expect(WaitMessage.render(pool: "xcode", result: .waitingForFolder(folder: Self.folder, holder: ahead), now: Self.now)
            == #"xcslot: waiting: /dd/Percolator-abc next for p/main "t2" 2m [1]"#)
    }

    @Test func waitLinePrintsAgainWhenTheFolderHolderChanges() {
        var reporter = WaitReporter(pool: "xcode")
        let one = AdmissionResult.waitingForFolder(folder: Self.folder, holder: Self.ticket(1, admitted: -5))
        #expect(reporter.line(for: one, now: Self.now) != nil)
        #expect(reporter.line(for: one, now: Self.now.addingTimeInterval(30)) == nil)
        #expect(reporter.line(for: .waitingForFolder(folder: Self.folder, holder: Self.ticket(3, admitted: -1)), now: Self.now) != nil)
        // Held by a waiter ahead, then by the same ticket once it runs: the line changes from "next for" to "in use by".
        #expect(reporter.line(for: .waitingForFolder(folder: Self.folder, holder: Self.ticket(4)), now: Self.now) != nil)
        #expect(reporter.line(for: .waitingForFolder(folder: Self.folder, holder: Self.ticket(4, admitted: 0)), now: Self.now) != nil)
        #expect(reporter.line(for: .waiting(position: 1, used: 1, budget: 1, holders: []), now: Self.now) != nil)
    }

    // MARK: Ticket format

    @Test func buildFolderDecodesTolerantly() throws {
        let decoder = StoreCoding.decoder()
        let base = #"{"seq":1,"pid":2,"pool":"xcode""#
        #expect(try decoder.decode(Ticket.self, from: Data((base + "}").utf8)).buildFolder == nil)
        #expect(try decoder.decode(Ticket.self, from: Data((base + #","buildFolder":7}"#).utf8)).buildFolder == nil)
        #expect(try decoder.decode(Ticket.self, from: Data((base + #","buildFolder":""}"#).utf8)).buildFolder == nil)
        let (data, onDisk) = try StoreCoding.encodeRoundTrip(Self.ticket(1))
        #expect(onDisk.buildFolder == Self.folder)
        #expect(String(decoding: data, as: UTF8.self).contains(#""buildFolder":"\/dd\/Percolator-abc""#))
    }

    // MARK: Which folder a command locks

    func exclusive(_ command: [String], env: [String: String] = [:]) -> String? {
        let probe = BuildState.probe(command: command, environment: env, cwd: "/work/repo", derivedDataRoot: "/dd") { _ in [] }
        return BuildState.exclusiveFolder(command: command, probe: probe)
    }

    @Test func buildingCommandsLockTheirFolder() {
        #expect(exclusive(["swift", "build"]) == "/work/repo/.build")
        #expect(exclusive(["xcrun", "swift", "build"]) == "/work/repo/.build")
        // `-n` before the tool is xcrun's (no cache), not xcodebuild's dry run.
        #expect(exclusive(["xcrun", "-n", "xcodebuild", "build", "-derivedDataPath", "d"]) == "/work/repo/d")
        #expect(exclusive(["swift", "test", "--scratch-path", "x/../y"]) == "/work/repo/y")
        #expect(exclusive(["xcodebuild", "build", "-derivedDataPath", "./dd/"]) == "/work/repo/dd")
        #expect(exclusive(["xcodebuild", "test", "-project", "A.xcodeproj"])?.hasPrefix("/dd/A-") == true)
        #expect(exclusive(["xcodebuild", "build-for-testing", "test-without-building", "-derivedDataPath", "d"]) == "/work/repo/d")
        #expect(exclusive(["scripts/test-package.sh"], env: [BuildState.folderVariable: "p/.build"]) == "/work/repo/p/.build")
    }

    @Test func testsWithoutBuildingAndUnknownCommandsLockNothing() {
        // test-without-building reads built products; it never opens the build database.
        #expect(exclusive(["xcodebuild", "test-without-building", "-derivedDataPath", "d"]) == nil)
        #expect(exclusive(["xcrun", "simctl", "bootstatus", "X"]) == nil)
        #expect(exclusive(["xcrun", "xcodebuild", "-derivedDataPath", "d", "-showBuildSettings"]) == nil)
        #expect(exclusive(["swift", "package", "resolve"]) == nil)
        // Info flags build nothing (the shim runs them unqueued; `xcslot run` must not hold them behind a build).
        #expect(exclusive(["xcodebuild", "-project", "A.xcodeproj", "-showBuildSettings"]) == nil)
        #expect(exclusive(["xcodebuild", "build", "-project", "A.xcodeproj", "-list"]) == nil)
    }

    /// One folder, one key: a symlinked spelling resolves to the real path; a missing tail (a cold build) is kept.
    @Test func theFolderIsTheResolvedPath() throws {
        let base = try #require(realpath(FileManager.default.temporaryDirectory.path, nil).map { String(cString: $0) })
        let real = base + "/bf-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: real + "/pkg", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: real) }
        try FileManager.default.createSymbolicLink(atPath: real + "/link", withDestinationPath: real + "/pkg")
        #expect(BuildState.resolved(real + "/link/.build") == real + "/pkg/.build")
        #expect(BuildState.resolved(real + "/pkg/.build/../.build/") == real + "/pkg/.build")
        #expect(BuildState.resolved("/nonexistent-\(UUID().uuidString)/x") .hasSuffix("/x"))
    }
}
