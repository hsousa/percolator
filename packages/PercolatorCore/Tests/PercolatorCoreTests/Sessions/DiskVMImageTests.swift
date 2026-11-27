import Foundation
import PercolatorProtocol
import Synchronization
import Testing
@testable import PercolatorCore

/// Golden VM images in `disk.usage`/`disk.reclaim` (#1044).
@Suite(.timeLimit(.minutes(1))) struct DiskVMImageTests {
    final class FakeImages: VMImageManaging {
        private let state: Mutex<(images: [DiskVMImage]?, deleted: [String], refusal: String?)>

        init(_ images: [DiskVMImage]?) { state = Mutex((images, [], nil)) }

        var deleted: [String] { state.withLock { $0.deleted } }
        func set(_ images: [DiskVMImage]?) { state.withLock { $0.images = images } }
        func refuse(_ reason: String) { state.withLock { $0.refusal = reason } }

        func images() async -> [DiskVMImage]? { state.withLock { $0.images } }

        func delete(build: String) async -> String? {
            state.withLock {
                if let refusal = $0.refusal { return refusal }
                $0.deleted.append(build)
                $0.images?.removeAll { $0.build == build }
                return nil
            }
        }
    }

    static func image(_ build: String, current: Bool?) -> DiskVMImage {
        DiskVMImage(build: build, name: "xcslot-golden-\(build)", sizeBytes: 80_000_000_000, current: current)
    }

    static let old = image("26A1", current: false)
    static let now = image("27C1", current: true)

    private func rig(_ images: FakeImages) async throws -> DiskRig {
        let r = try await DiskRig.make()
        await r.manager.setVMImages(images)
        return r
    }

    private func usage(_ r: DiskRig, refresh: Bool? = nil, session: SessionID? = nil) async throws -> DiskUsage {
        try await r.manager.diskUsage(DiskUsageParams(projectID: r.project.id, refresh: refresh, sessionID: session))
    }

    private func reclaim(_ r: DiskRig, dryRun: Bool, build: String? = nil) async throws -> DiskReclaimResult {
        let items = build.map { [DiskReclaimItem(kind: .vmImage, build: $0)] }
        return try await r.manager.diskReclaim(DiskReclaimParams(projectID: r.project.id, dryRun: dryRun, items: items))
    }

    @Test func usageListsTheHostsImagesButNotForASession() async throws {
        let images = FakeImages([Self.old, Self.now])
        let r = try await rig(images)
        defer { r.f.temp.remove() }
        #expect(try await usage(r).vmImages == [Self.old, Self.now])
        #expect(try await usage(r, session: r.heldSession.id).vmImages == nil)
        images.set([])
        #expect(try await usage(r, refresh: true).vmImages == nil)
        images.set(nil)
        #expect(try await usage(r, refresh: true).vmImages == nil)
    }

    @Test func onlyImagesKnownNotToBeCurrentAreOffered() async throws {
        let images = FakeImages([Self.old, Self.now, Self.image("25X1", current: nil)])
        let r = try await rig(images)
        defer { r.f.temp.remove() }
        let offered = try await reclaim(r, dryRun: true).entries.filter { $0.item.kind == .vmImage }
        #expect(offered == [
            DiskReclaimEntry(item: DiskReclaimItem(kind: .vmImage, build: "26A1"), bytes: 80_000_000_000, outcome: .candidate)
        ])
        #expect(images.deleted.isEmpty)
    }

    @Test func aReclaimDeletesTheImageAndDropsTheCachedUsage() async throws {
        let images = FakeImages([Self.old, Self.now])
        let r = try await rig(images)
        defer { r.f.temp.remove() }
        _ = try await usage(r)
        let result = try await reclaim(r, dryRun: false, build: "26A1")
        #expect(result.entries.map(\.outcome) == [.removed])
        #expect(result.freedBytes == 80_000_000_000)
        #expect(images.deleted == ["26A1"])
        #expect(try await usage(r).vmImages == [Self.now])
    }

    /// Re-read at its turn: the current image, an unknown build, one that is gone, or a refusal from xcslot stay.
    @Test func anImageThatMayNotGoIsSkipped() async throws {
        let images = FakeImages([Self.old, Self.now, Self.image("25X1", current: nil)])
        let r = try await rig(images)
        defer { r.f.temp.remove() }
        func reason(_ build: String) async throws -> String? {
            let result = try await reclaim(r, dryRun: false, build: build)
            #expect(result.entries.map(\.outcome) == [.skipped] && result.freedBytes == 0, "\(build)")
            return result.entries.first?.reason
        }
        #expect(try await reason("27C1") == "It is the current Xcode's image")
        #expect(try await reason("25X1") == "Couldn't tell this host's Xcode build")
        #expect(try await reason("1A1") == "No such VM image")
        images.refuse("xcslot-golden-26A1 is in use")
        #expect(try await reason("26A1") == "xcslot-golden-26A1 is in use")
        // The Xcode switched since the dry run.
        images.set([Self.image("26A1", current: true)])
        #expect(try await reason("26A1") == "It is the current Xcode's image")
        images.set(nil)
        #expect(try await reason("26A1") == "Couldn't read the host's VM images")
        let nameless = try await r.manager.diskReclaim(
            DiskReclaimParams(projectID: r.project.id, dryRun: false, items: [DiskReclaimItem(kind: .vmImage)]))
        #expect(nameless.entries.map(\.reason) == ["No such VM image"])
        #expect(images.deleted.isEmpty)
    }
}
