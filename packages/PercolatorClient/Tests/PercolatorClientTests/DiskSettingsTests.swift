import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorClient

/// #805: the project Settings' Disk section and Reclaim sheet: the store's `disk.*` requests and scan progress, the
/// usage model, its presentation and the reclaim model.
@MainActor @Suite(.timeLimit(.minutes(1))) struct DiskSettingsTests {
    private func connected(_ link: ScriptedLink) async -> DaemonStore {
        let connector = ScriptedConnector()
        connector.enqueue(link)
        let store = DaemonStore(connector: connector, sleep: SleepGate().sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        return store
    }

    private func usageRequests(_ link: ScriptedLink) -> [DiskUsageParams] {
        link.requests.compactMap { if case .diskUsage(let params) = $0 { params } else { nil } }
    }

    private func reclaimRequests(_ link: ScriptedLink) -> [DiskReclaimParams] {
        link.requests.compactMap { if case .diskReclaim(let params) = $0 { params } else { nil } }
    }

    // MARK: Store

    @Test func theStoreAsksForUsageAndReclaimAndThrowsRefusals() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { request in
            switch request {
            case .diskUsage: .diskUsage(Disk.usage())
            case .diskReclaim(let params) where params.dryRun: .diskReclaim(Disk.candidates)
            case .diskReclaim: .failure(ProtocolError(code: .notFound, message: "gone"))
            default: .accepted
            }
        }
        let store = await connected(link)
        #expect(try await store.diskUsage(Disk.project.id, refresh: true) == Disk.usage())
        #expect(try await store.reclaimDisk(Disk.project.id, dryRun: true) == Disk.candidates)
        await #expect(throws: ProtocolError.self) {
            try await store.reclaimDisk(Disk.project.id, dryRun: false, items: [Disk.automatic])
        }
        #expect(usageRequests(link) == [DiskUsageParams(projectID: Disk.project.id, refresh: true)])
        #expect(reclaimRequests(link) == [
            DiskReclaimParams(projectID: Disk.project.id, dryRun: true),
            DiskReclaimParams(projectID: Disk.project.id, dryRun: false, items: [Disk.automatic]),
        ])
        await store.stop()
    }

    @Test func anotherAnswerIsUnexpectedAndNoLinkThrows() async {
        let link = ScriptedLink(welcome: Fixtures.welcome())
        let store = await connected(link)
        await #expect(throws: ClientError.unexpectedResponse) { try await store.diskUsage(Disk.project.id) }
        await #expect(throws: ClientError.unexpectedResponse) { try await store.reclaimDisk(Disk.project.id, dryRun: true) }
        await store.stop()
        let idle = DaemonStore(connector: ScriptedConnector(), sleep: SleepGate().sleeper)
        await #expect(throws: ClientError.connectionClosed) { try await idle.diskUsage(Disk.project.id) }
    }

    @Test func scanProgressIsMirroredPerProjectAndDroppedWithTheProject() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]))
        let store = await connected(link)
        link.emit(1, .diskUsageProgress(DiskUsageProgress(projectID: Disk.project.id, done: 1, total: 3)))
        await waitUntil { store.diskScanProgress[Disk.project.id]?.done == 1 }
        link.emit(2, .projectRemoved(ProjectRemoved(projectID: Disk.project.id)))
        await waitUntil { store.diskScanProgress[Disk.project.id] == nil }
        await store.stop()
    }

    @Test func aNewLinkStartsWithNoScanProgress() async {
        let first = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]))
        let second = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]))
        let connector = ScriptedConnector()
        connector.enqueue(first)
        connector.enqueue(second)
        let gate = SleepGate()
        let store = DaemonStore(connector: connector, sleep: gate.sleeper)
        store.start()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        first.emit(1, .diskUsageProgress(DiskUsageProgress(projectID: Disk.project.id, done: 1, total: 3)))
        await waitUntil { store.diskScanProgress[Disk.project.id] != nil }
        first.drop()
        await waitUntil { store.connection == .reconnecting(attempt: 1) }
        gate.release()
        await waitUntil { store.connection == .connected(daemonVersion: "test") }
        #expect(store.diskScanProgress.isEmpty)
        await store.stop()
    }

    // MARK: Usage model

    @Test func openingAsksOnceFromTheCacheAndRescanRefreshes() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { _ in .diskUsage(Disk.usage()) }
        let store = await connected(link)
        let model = DiskUsageModel(projectID: Disk.project.id, store: store)
        #expect(model.phase == .idle && model.usage == nil)
        await model.open()
        #expect(model.phase == .loaded && model.usage == Disk.usage())
        await model.open()
        #expect(usageRequests(link).map(\.refresh) == [false])
        await model.rescan()
        #expect(usageRequests(link).map(\.refresh) == [false, true])
        await store.stop()
    }

    @Test func aFailedScanKeepsTheLastUsageAndRetries() async {
        let fails = Mutex(false)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { _ in
            fails.withLock { $0 } ? .failure(ProtocolError(code: .notFound, message: "gone")) : .diskUsage(Disk.usage())
        }
        let store = await connected(link)
        let model = DiskUsageModel(projectID: Disk.project.id, store: store)
        await model.open()
        fails.withLock { $0 = true }
        await model.rescan()
        #expect(model.phase == .failed && model.failure is ProtocolError && model.usage == Disk.usage())
        fails.withLock { $0 = false }
        await model.rescan()
        #expect(model.phase == .loaded && model.failure == nil)
        await store.stop()
    }

    @Test func anOlderScansAnswerNeverReplacesANewerOne() async {
        let hold = Hold()
        let count = Mutex(0)
        let older = Disk.usage(scannedAt: Date(timeIntervalSince1970: 1))
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]), responder: { _ in
            count.withLock { $0 += 1; return $0 } == 1 ? .diskUsage(older) : .diskUsage(Disk.usage())
        }, beforeAnswering: { request in
            if case .diskUsage(let params) = request, params.refresh == false { await hold.arrive() }
        })
        let store = await connected(link)
        let model = DiskUsageModel(projectID: Disk.project.id, store: store)
        let first = Task { await model.open() }
        await hold.arrived()
        await model.rescan()
        hold.release()
        await first.value
        #expect(model.usage == Disk.usage() && model.phase == .loaded)
        await store.stop()
    }

    @Test func progressShowsOnlyWhileScanningAndUnfinished() async {
        let hold = Hold()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]), responder: { _ in .diskUsage(Disk.usage()) },
                                beforeAnswering: { _ in await hold.arrive() })
        let store = await connected(link)
        let model = DiskUsageModel(projectID: Disk.project.id, store: store)
        // A finished scan's last count, left from before, isn't this scan's progress.
        link.emit(1, .diskUsageProgress(DiskUsageProgress(projectID: Disk.project.id, done: 3, total: 3)))
        await waitUntil { store.diskScanProgress[Disk.project.id] != nil }
        let opening = Task { await model.open() }
        await hold.arrived()
        #expect(model.phase == .scanning && model.progress == nil && model.progressText == "Scanning…")
        link.emit(2, .diskUsageProgress(DiskUsageProgress(projectID: Disk.project.id, done: 1, total: 3)))
        await waitUntil { model.progress?.done == 1 }
        #expect(model.progressText == "Scanning 1 of 3…")
        hold.release()
        await opening.value
        #expect(model.progress == nil && model.progressText == nil)
        await store.stop()
    }

    @Test func aScanJoiningOneUnderWayShowsItsCountAtOnce() async {
        let hold = Hold()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]), responder: { _ in .diskUsage(Disk.usage()) },
                                beforeAnswering: { _ in await hold.arrive() })
        let store = await connected(link)
        // Another window's scan is at 2 of 5 when this one opens: the daemon joins them.
        link.emit(1, .diskUsageProgress(DiskUsageProgress(projectID: Disk.project.id, done: 2, total: 5)))
        await waitUntil { store.diskScanProgress[Disk.project.id] != nil }
        let model = DiskUsageModel(projectID: Disk.project.id, store: store)
        let opening = Task { await model.open() }
        await hold.arrived()
        #expect(model.progressText == "Scanning 2 of 5…")
        hold.release()
        await opening.value
        await store.stop()
    }

    // MARK: Presentation

    @Test func thePresentationNamesCheckoutsBiggestFirstWithTheirParts() throws {
        let names = [SessionID(host: Fixtures.host, local: "s-main"): "main"]
        let shown = DiskUsagePresentation(usage: Disk.usage(), projectPath: Disk.root) { names[$0] }
        #expect(shown.checkouts.map(\.title) == ["main", "Free worktree", "Project folder"])
        try #require(shown.checkouts.count == 3 && shown.volumes.count == 1)
        let main = shown.checkouts[0]
        #expect(main.totalBytes == 14_000_000_000 && main.totalText == Disk.bytes(14_000_000_000))
        #expect(main.detail == "demo-1 · Worktree \(Disk.bytes(9_000_000_000)) · DerivedData \(Disk.bytes(3_000_000_000)) · Simulators \(Disk.bytes(2_000_000_000)) · \(Disk.bytes(4_000_000_000)) disposable")
        #expect(shown.checkouts[1].detail == "demo-2 · Worktree \(Disk.bytes(5_000_000_000))")
        #expect(shown.volumes[0].isLow)
        #expect(shown.volumes[0].text == "\(Disk.bytes(40_000_000_000)) free of \(Disk.bytes(1_000_000_000_000))")
        #expect(shown.freeSlotsText == "1 free worktree")
        #expect(shown.totalText == Disk.bytes(19_001_000_000))
        #expect(shown.titles[Disk.slotA] == "main" && shown.titles[Disk.slotB] == "Free worktree")
    }

    @Test func thePresentationOfUnnamedHeldSlotsEmptyListsAndHealthyVolumes() throws {
        let usage = DiskUsage(projectID: Disk.project.id, scannedAt: Disk.scanned, volumes: [
            DiskVolumeUsage(path: "/Volumes/Work", freeBytes: 900, totalBytes: 1000),
        ], checkouts: [
            DiskCheckoutUsage(path: Disk.slotA, sessionIDs: [SessionID(host: Fixtures.host, local: "gone")], slot: .held,
                              worktreeBytes: 10, derivedDataBytes: 0, simulatorBytes: 0, disposableBytes: 0),
            DiskCheckoutUsage(path: "/elsewhere/adopted", sessionIDs: [], slot: nil, worktreeBytes: 5, derivedDataBytes: 0,
                              simulatorBytes: 0, disposableBytes: 0),
        ])
        let shown = DiskUsagePresentation(usage: usage, projectPath: Disk.root) { _ in nil }
        #expect(shown.checkouts.map(\.title) == ["Worktree in use", "adopted"])
        // The daemon's canonical root path differs from the project's (a symlink, /var): a root session names it.
        let home = SessionID(host: Fixtures.host, local: "home")
        let aliased = DiskUsage(projectID: Disk.project.id, scannedAt: Disk.scanned, volumes: [], checkouts: [
            DiskCheckoutUsage(path: "/private/tmp/demo", sessionIDs: [home], slot: nil, worktreeBytes: 1, derivedDataBytes: 0,
                              simulatorBytes: 0, disposableBytes: 0),
        ])
        #expect(DiskUsagePresentation(usage: aliased, projectPath: Disk.root, rootSessionIDs: [home]) { _ in "demo" }
            .checkouts.map(\.title) == ["Project folder"])
        // Without a root session naming it, it is just a folder.
        #expect(DiskUsagePresentation(usage: aliased, projectPath: Disk.root) { _ in "demo" }.checkouts.map(\.title) != ["Project folder"])
        let slashed = DiskUsagePresentation(usage: Disk.usage(), projectPath: Disk.root + "/") { _ in nil }
        #expect(slashed.checkouts.last?.title == "Project folder")
        try #require(shown.volumes.count == 1)
        #expect(shown.volumes[0].title == "Work" && !shown.volumes[0].isLow)
        #expect(shown.freeSlotsText == "No free worktrees")
        let empty = DiskUsagePresentation(usage: DiskUsage(projectID: Disk.project.id, scannedAt: Disk.scanned, volumes: [],
                                                           checkouts: []), projectPath: Disk.root) { _ in nil }
        #expect(empty.isEmpty && empty.volumes.isEmpty)
        #expect(!shown.isEmpty)
        let rootVolume = DiskUsagePresentation(usage: Disk.usage(), projectPath: Disk.root) { _ in nil }
        #expect(rootVolume.volumes.first?.title == "/")
        let free2 = DiskUsagePresentation(usage: DiskUsage(projectID: Disk.project.id, scannedAt: Disk.scanned, volumes: [], checkouts: [
            DiskCheckoutUsage(path: Disk.slotA, sessionIDs: [], slot: .free, worktreeBytes: 1, derivedDataBytes: 0, simulatorBytes: 0, disposableBytes: 0),
            DiskCheckoutUsage(path: Disk.slotB, sessionIDs: [], slot: .free, worktreeBytes: 1, derivedDataBytes: 0, simulatorBytes: 0, disposableBytes: 0),
        ]), projectPath: Disk.root) { _ in nil }
        #expect(free2.freeSlotsText == "2 free worktrees")
    }

    // MARK: VM images (#1044)

    @Test func thePresentationListsVMImagesCurrentFirstOutsideTheTotal() {
        var usage = Disk.usage()
        usage.vmImages = [
            DiskVMImage(build: "26A1", name: "xcslot-golden-26A1", sizeBytes: 80_000_000_000, current: false),
            DiskVMImage(build: "27C5", name: "xcslot-golden-27C5", sizeBytes: 85_000_000_000, current: true),
        ]
        let shown = DiskUsagePresentation(usage: usage, projectPath: Disk.root) { _ in nil }
        #expect(shown.vmImages.map(\.title) == ["VM image for Xcode 27C5", "VM image for Xcode 26A1"])
        #expect(shown.vmImages.map(\.detail) == ["Current Xcode", "Another Xcode"])
        #expect(shown.vmImages.map(\.totalText) == [Disk.bytes(85_000_000_000), Disk.bytes(80_000_000_000)])
        #expect(shown.vmImages.map(\.id) == ["27C5", "26A1"])
        #expect(shown.totalText == Disk.bytes(19_001_000_000), "host-wide: never part of the project's total")
        // Others: newest build first, by number.
        usage.vmImages = ["26A9", "26A100", "27A1"].map { DiskVMImage(build: $0, name: $0, sizeBytes: 1, current: false) }
        #expect(DiskUsagePresentation(usage: usage, projectPath: Disk.root) { _ in nil }.vmImages.map(\.id) == ["27A1", "26A100", "26A9"])
        usage.vmImages = [DiskVMImage(build: "26A1", name: "xcslot-golden-26A1", sizeBytes: 1, current: nil)]
        #expect(DiskUsagePresentation(usage: usage, projectPath: Disk.root) { _ in nil }.vmImages.map(\.detail)
            == ["Shared by every project on this host"])
        #expect(DiskUsagePresentation(usage: Disk.usage(), projectPath: Disk.root) { _ in nil }.vmImages.isEmpty)
    }

    @Test func aCheckoutWhoseVMResultsArentIgnoredSaysSo() {
        var usage = Disk.usage()
        for index in usage.checkouts.indices { usage.checkouts[index].vmResultsNotIgnored = true }
        let shown = DiskUsagePresentation(usage: usage, projectPath: Disk.root) { _ in nil }
        #expect(!shown.checkouts.isEmpty)
        #expect(shown.checkouts.allSatisfy { $0.detail.hasSuffix("VM test results kept: git doesn't ignore .build/") })
        #expect(!DiskUsagePresentation(usage: Disk.usage(), projectPath: Disk.root) { _ in nil }
            .checkouts.contains { $0.detail.contains("VM test results") })
    }

    @Test func aVMImageCandidateIsListedAndNeverPreselected() async {
        let item = DiskReclaimItem(kind: .vmImage, build: "26A1")
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { request in
            switch request {
            case .diskReclaim(let params):
                .diskReclaim(DiskReclaimResult(projectID: params.projectID, dryRun: true, entries: [
                    DiskReclaimEntry(item: item, bytes: 80_000_000_000, outcome: .candidate),
                ], freedBytes: 0))
            default: .accepted
            }
        }
        let store = await connected(link)
        let model = DiskReclaimModel(projectID: Disk.project.id, store: store, titles: [:]) {}
        await model.load()
        #expect(model.rows.map(\.title) == ["VM image for Xcode 26A1"])
        #expect(model.rows.map(\.detail) == ["Golden image of another Xcode, shared by every project on this host"])
        #expect(model.selected.isEmpty && !model.canReclaim)
        model.toggle(item)
        #expect(model.canReclaim)
        await store.stop()
    }

    // MARK: Reclaim model

    private func reclaimModel(_ store: DaemonStore, reclaimed: (@MainActor () -> Void)? = nil) -> DiskReclaimModel {
        DiskReclaimModel(projectID: Disk.project.id, store: store, titles: [Disk.slotA: "main"], onReclaimed: reclaimed ?? {})
    }

    @Test func theDryRunPreselectsTheAutomaticSetAndOffersTheRestOptIn() async throws {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { _ in .diskReclaim(Disk.candidates) }
        let store = await connected(link)
        let model = reclaimModel(store)
        await model.load()
        #expect(model.phase == .ready)
        #expect(model.rows.map(\.item) == [Disk.automatic, Disk.buildOutput, Disk.freeSlot, Disk.caches])
        try #require(model.rows.count == 4)
        #expect(model.rows.map(\.title) == ["Disposable build output", "Build output of main", "Free worktree", "Simulator caches"])
        #expect(model.rows[2].detail.contains("demo-2") && model.rows[3].detail.contains("ABCD-1234"))
        #expect(model.rows[1].id == Disk.buildOutput && model.rows[1].bytesText == Disk.bytes(7_000_000_000))
        #expect(model.selected == [Disk.automatic])
        #expect(model.selectedBytes == 4_000_000_000 && model.totalText == "Reclaim \(Disk.bytes(4_000_000_000))")
        model.toggle(Disk.freeSlot)
        #expect(model.selectedBytes == 9_000_000_000 && model.isSelected(Disk.freeSlot))
        model.toggle(Disk.automatic)
        model.toggle(Disk.freeSlot)
        #expect(model.selected.isEmpty && !model.canReclaim)
        #expect(reclaimRequests(link) == [DiskReclaimParams(projectID: Disk.project.id, dryRun: true)])
        await store.stop()
    }

    @Test func aSecondLoadWhileOneRunsSendsNothing() async {
        let hold = Hold()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]), responder: { _ in .diskReclaim(Disk.candidates) },
                                beforeAnswering: { request in if case .diskReclaim = request { await hold.arrive() } })
        let store = await connected(link)
        let model = reclaimModel(store)
        let first = Task { await model.load() }
        await hold.arrived()
        // A second request (the regression) parks on the hold too: the deadline unparks it, so it fails, never hangs.
        await withDeadline("the second load", limit: .seconds(5)) { await model.load() } unpark: { hold.unpark() }
        hold.release()
        await first.value
        #expect(reclaimRequests(link).count == 1 && model.phase == .ready)
        await store.stop()
    }

    @Test func nothingToReclaimWhenNoCandidateHasBytes() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { _ in
            .diskReclaim(Disk.dryRun([
                DiskReclaimEntry(item: Disk.automatic, bytes: 0, outcome: .candidate),
                DiskReclaimEntry(item: Disk.freeSlot, bytes: 0, outcome: .skipped, reason: "in use"),
            ]))
        }
        let store = await connected(link)
        let model = reclaimModel(store)
        await model.load()
        #expect(model.phase == .nothing && model.rows.isEmpty && !model.canReclaim)
        await store.stop()
    }

    @Test func aFailedDryRunShowsItsErrorAndRetries() async {
        let fails = Mutex(true)
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { _ in
            fails.withLock { $0 } ? .failure(ProtocolError(code: .invalidRequest, message: "not git")) : .diskReclaim(Disk.candidates)
        }
        let store = await connected(link)
        let model = reclaimModel(store)
        await model.load()
        #expect(model.phase == .failed && model.failure is ProtocolError)
        fails.withLock { $0 = false }
        await model.load()
        #expect(model.phase == .ready && model.failure == nil)
        await store.stop()
    }

    @Test func reclaimSendsTheChosenItemsInListOrderOnceAndReportsTheResult() async {
        let hold = Hold()
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project]), responder: { request in
            guard case .diskReclaim(let params) = request, !params.dryRun else { return .diskReclaim(Disk.candidates) }
            return .diskReclaim(DiskReclaimResult(projectID: Disk.project.id, dryRun: false, entries: [
                DiskReclaimEntry(item: Disk.automatic, bytes: 4_000_000_000, outcome: .removed),
                DiskReclaimEntry(item: Disk.freeSlot, bytes: 0, outcome: .skipped, reason: "in use"),
            ], freedBytes: 4_000_000_000))
        }, beforeAnswering: { request in
            if case .diskReclaim(let params) = request, !params.dryRun { await hold.arrive() }
        })
        let store = await connected(link)
        let reclaimed = Mutex(0)
        let model = reclaimModel(store) { reclaimed.withLock { $0 += 1 } }
        await model.load()
        model.toggle(Disk.freeSlot)
        let running = Task { await model.reclaim() }
        await hold.arrived()
        #expect(model.phase == .reclaiming && !model.canReclaim)
        await model.reclaim()  // a second click while one runs sends nothing
        model.toggle(Disk.caches)  // the choice is fixed while it runs
        hold.release()
        await running.value
        let sent = reclaimRequests(link).filter { !$0.dryRun }
        #expect(sent == [DiskReclaimParams(projectID: Disk.project.id, dryRun: false, items: [Disk.automatic, Disk.freeSlot])])
        #expect(model.phase == .done && reclaimed.withLock { $0 } == 1)
        #expect(model.doneText == "Freed \(Disk.bytes(4_000_000_000)). 1 item was skipped: in use.")
        await store.stop()
    }

    @Test func aRefusedReclaimReturnsToTheListWithItsError() async {
        let link = ScriptedLink(welcome: Fixtures.welcome(projects: [Disk.project])) { request in
            guard case .diskReclaim(let params) = request, !params.dryRun else { return .diskReclaim(Disk.candidates) }
            return .failure(ProtocolError(code: .notFound, message: "gone"))
        }
        let store = await connected(link)
        let reclaimed = Mutex(0)
        let model = reclaimModel(store) { reclaimed.withLock { $0 += 1 } }
        await model.load()
        await model.reclaim()
        #expect(model.phase == .ready && model.failure is ProtocolError && model.selected == [Disk.automatic])
        #expect(reclaimed.withLock { $0 } == 0)
        await store.stop()
    }

    @Test func theDoneTextCoversNothingFreedAndSeveralSkips() {
        let none = DiskReclaimModel.doneText(DiskReclaimResult(projectID: Disk.project.id, dryRun: false, entries: [], freedBytes: 0))
        #expect(none == "Nothing was freed.")
        let skips = DiskReclaimModel.doneText(DiskReclaimResult(projectID: Disk.project.id, dryRun: false, entries: [
            DiskReclaimEntry(item: Disk.freeSlot, bytes: 0, outcome: .skipped, reason: "in use"),
            DiskReclaimEntry(item: Disk.caches, bytes: 0, outcome: .skipped),
        ], freedBytes: 0))
        #expect(skips == "Nothing was freed. 2 items were skipped.")
    }
}

/// Fixtures outside the main-actor suite, so responders (Sendable closures) read them.
private enum Disk {
    static let project = Fixtures.project()
    static let root = "/tmp/demo"
    static let slotA = "/w/demo-1"
    static let slotB = "/w/demo-2"
    static let scanned = Date(timeIntervalSince1970: 1_000_000)

    static func usage(scannedAt: Date = scanned) -> DiskUsage {
        DiskUsage(projectID: project.id, scannedAt: scannedAt, volumes: [
            DiskVolumeUsage(path: "/", freeBytes: 40_000_000_000, totalBytes: 1_000_000_000_000, lowSpaceBytes: 50_000_000_000),
        ], checkouts: [
            DiskCheckoutUsage(path: root, sessionIDs: [], slot: nil, worktreeBytes: 1_000_000, derivedDataBytes: 0,
                              simulatorBytes: 0, disposableBytes: 0),
            DiskCheckoutUsage(path: slotA, sessionIDs: [SessionID(host: Fixtures.host, local: "s-main")], slot: .held,
                              worktreeBytes: 9_000_000_000, derivedDataBytes: 3_000_000_000, simulatorBytes: 2_000_000_000,
                              disposableBytes: 4_000_000_000),
            DiskCheckoutUsage(path: slotB, sessionIDs: [], slot: .free, worktreeBytes: 5_000_000_000, derivedDataBytes: 0,
                              simulatorBytes: 0, disposableBytes: 0),
        ])
    }

    static func dryRun(_ entries: [DiskReclaimEntry]) -> DiskReclaimResult {
        DiskReclaimResult(projectID: project.id, dryRun: true, entries: entries, freedBytes: 0)
    }

    static let automatic = DiskReclaimItem(kind: .automatic)
    static let freeSlot = DiskReclaimItem(kind: .freeSlot, path: slotB)
    static let buildOutput = DiskReclaimItem(kind: .slotBuildOutput, path: slotA)
    static let caches = DiskReclaimItem(kind: .simulatorCaches, udid: "ABCD-1234")

    static let candidates = dryRun([
        DiskReclaimEntry(item: caches, bytes: 300_000_000, outcome: .candidate),
        DiskReclaimEntry(item: freeSlot, bytes: 5_000_000_000, outcome: .candidate),
        DiskReclaimEntry(item: automatic, bytes: 4_000_000_000, outcome: .candidate),
        DiskReclaimEntry(item: buildOutput, bytes: 7_000_000_000, outcome: .candidate),
    ])

    static func bytes(_ value: Int64) -> String { value.formatted(.byteCount(style: .file)) }
}
