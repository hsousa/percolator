import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorUI

@Suite(.timeLimit(.minutes(1))) struct VMImagePresentationTests {
    private static let old = VMImage(build: "26A1", name: "xcslot-golden-26A1", sizeBytes: 80_000_000_000)
    private static let now = VMImage(build: "27A1", name: "xcslot-golden-27A1", sizeBytes: 85_000_000_000)

    private func shown(_ state: VMImageState?) -> VMImagePresentation { VMImagePresentation(state: state) }

    @Test func nothingKnownIsChecking() {
        for state in [nil, VMImageState(), VMImageState(screenRunAt: .distantPast)] {
            let shown = shown(state)
            #expect(shown.status == .checking)
            #expect(!shown.offersSetUp && shown.images.isEmpty && shown.failure == nil)
        }
    }

    @Test func aFailedReadSaysWhyInsteadOfChecking() {
        let shown = shown(VMImageState(failure: "xcslot couldn't read the VM images"))
        #expect(shown.status == .unknown)
        #expect(shown.failure == "xcslot couldn't read the VM images")
        #expect(!shown.offersSetUp)
    }

    @Test func withoutTartItOffersTheInstallLine() {
        let shown = shown(VMImageState(tart: false, images: [], currentBuild: "27A1"))
        #expect(shown.status == .tartMissing)
        #expect(VMImagePresentation.installCommand == "brew install openai/tools/tart")
        #expect(!shown.offersSetUp)
    }

    @Test func withoutTheCurrentXcodesImageItOffersSetUp() {
        let shown = shown(VMImageState(tart: true, images: [Self.old], currentBuild: "27A1"))
        #expect(shown.status == .noImage(build: "27A1"))
        #expect(shown.offersSetUp)
        #expect(shown.images.map(\.isCurrent) == [false])
    }

    @Test func anUnknownXcodeBuildOffersNothing() {
        let shown = shown(VMImageState(tart: true, images: [Self.old], currentBuild: nil))
        #expect(shown.status == .unknown)
        #expect(!shown.offersSetUp)
        #expect(shown.images.map(\.build) == ["26A1"])
    }

    @Test func readyNamesTheImageAndSizeCurrentFirst() {
        let shown = shown(VMImageState(tart: true, images: [Self.old, Self.now], currentBuild: "27A1"))
        #expect(shown.status == .ready(name: "xcslot-golden-27A1"))
        #expect(!shown.offersSetUp)
        #expect(shown.images.map(\.build) == ["27A1", "26A1"])
        #expect(shown.images.map(\.isCurrent) == [true, false])
        #expect(shown.images.map(\.id) == ["27A1", "26A1"])
        #expect(shown.images[0].title.contains("27A1"))
        #expect(shown.images[0].size == Int64(85_000_000_000).formatted(.byteCount(style: .file)))
        #expect(shown.images[0].detail.contains(shown.images[0].size) && shown.images[0].detail.contains("current Xcode"))
        #expect(!shown.images[1].detail.contains("current Xcode"))
    }

    @Test func settingUpShowsItsProgressOverEverythingElse() {
        let progress = VMImageProgress(step: "pulling ghcr.io/x", percent: 40)
        let shown = shown(VMImageState(tart: true, images: [Self.old], currentBuild: "27A1", setup: progress))
        #expect(shown.status == .settingUp(step: "pulling ghcr.io/x", percent: 40))
        #expect(!shown.offersSetUp)
        #expect(self.shown(VMImageState(setup: VMImageProgress())).status == .settingUp(step: nil, percent: nil))
    }

    @Test func aFailedSetUpCanBeTriedAgain() {
        let shown = shown(VMImageState(tart: true, images: [], currentBuild: "27A1", failure: "tart exited 1"))
        #expect(shown.offersSetUp && shown.failure == "tart exited 1")
    }

    @Test func theConfirmationNamesTheDownloadAndTheDisk() {
        for part in ["60 GB", "85 GB", "150 GB"] { #expect(VMImagePresentation.setUpWarning.contains(part)) }
    }

    @Test(arguments: [
        (VMImageState(tart: false, screenRunAt: .distantPast), false, true),
        (VMImageState(tart: true, images: [], currentBuild: "27A1", screenRunAt: .distantPast), false, true),
        // Seen once already.
        (VMImageState(tart: false, screenRunAt: .distantPast), true, false),
        // No screen run.
        (VMImageState(tart: false), false, false),
        // Set up since.
        (VMImageState(tart: true, images: [VMImage(build: "27A1", name: "n", sizeBytes: 1)], currentBuild: "27A1", screenRunAt: .distantPast), false, false),
        // Being set up.
        (VMImageState(tart: true, images: [], currentBuild: "27A1", setup: VMImageProgress(), screenRunAt: .distantPast), false, false),
        // Not read yet: decided once it is.
        (VMImageState(screenRunAt: .distantPast), false, false),
    ])
    func theScreenRunNotice(state: VMImageState, seen: Bool, shows: Bool) {
        #expect(VMScreenRunNotice.shows(state, seen: seen) == shows)
        // Even images already read: they may be older than the run.
        let reads = !seen && state.screenRunAt != nil
        #expect(VMScreenRunNotice.needsRead(state, seen: seen) == reads)
    }
}
