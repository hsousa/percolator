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

    // One row per installed Xcode (#1067, ADR 0031)

    private static let installs = XcodePickerModelTests.installs
    private static let betaImage = VMImage(build: "27D5", name: "xcslot-golden-27D5", sizeBytes: 85_000_000_000)
    private static let releaseImage = VMImage(build: "27C5050", name: "xcslot-golden-27C5050", sizeBytes: 85_000_000_000)

    private func rows(_ state: VMImageState?, _ xcodes: [XcodeInstall]? = installs) -> VMImagePresentation {
        VMImagePresentation(state: state, xcodes: xcodes)
    }

    @Test func eachInstalledXcodeIsARowWithItsAction() {
        let state = VMImageState(tart: true, images: [Self.releaseImage, Self.old], currentBuild: "27C5050")
        let shown = rows(state)
        #expect(shown.xcodeRows.map(\.id) == ["27D5", "27C5050", "26E1"])
        #expect(shown.xcodeRows.map(\.state) == [.missing, .ready(name: "xcslot-golden-27C5050"), .missing])
        #expect(shown.xcodeRows.map(\.action) == [.setUp, nil, .setUp])
        #expect(shown.xcodeRows.map(\.title) == ["Xcode 27.3 beta 2", "Xcode 27.2", "Xcode 26.4"])
        #expect(shown.xcodeRows[1].isDefault && !shown.xcodeRows[0].isDefault)
        // 26A1 belongs to no installed Xcode: its own deletable row; the ready one's image is in its Xcode's row.
        #expect(shown.otherImages.map(\.build) == ["26A1"])
        #expect(shown.xcodeRows[1].image?.build == "27C5050")
    }

    @Test func anImageOfNoInstalledXcodeIsMarkedUnused() {
        let shown = rows(VMImageState(tart: true, images: [Self.releaseImage, Self.old], currentBuild: "27C5050"))
        #expect(shown.xcodeRows[1].action == nil)
        #expect(shown.otherImages.map(\.isUnused) == [true])
        #expect(shown.otherImages[0].title.contains("Unused") && shown.otherImages[0].detail.contains("No installed Xcode"))
        // Without the host's Xcode list nothing is known to be unused.
        #expect(rows(VMImageState(tart: true, images: [Self.old], currentBuild: "27C5050"), nil).otherImages.map(\.isUnused) == [false])
    }

    @Test func theRunningSetUpIsItsXcodesRowAndBlocksTheOthers() {
        let state = VMImageState(
            tart: true, images: [Self.releaseImage], currentBuild: "27C5050", setup: VMImageProgress(step: "pulling", percent: 5, xcode: "27D5"))
        let shown = rows(state)
        #expect(shown.xcodeRows[0].state == .settingUp(step: "pulling", percent: 5))
        #expect(shown.xcodeRows[0].action == .cancel)
        #expect(shown.xcodeRows[1].action == nil && shown.xcodeRows[2].action == nil)
        #expect(shown.xcodeRows[1].state == .ready(name: "xcslot-golden-27C5050"))
    }

    @Test func aSetUpWithoutAnXcodeIsTheActiveOnes() {
        let state = VMImageState(tart: true, images: [], currentBuild: "26E1", setup: VMImageProgress(step: "s"))
        #expect(rows(state).xcodeRows.map(\.action) == [nil, nil, .cancel])
        // Asked by version.
        let byVersion = VMImageState(tart: true, images: [], currentBuild: "26E1", setup: VMImageProgress(xcode: "27.2"))
        #expect(rows(byVersion).xcodeRows.map(\.action) == [nil, .cancel, nil])
    }

    @Test func aFailedPreCheckOffersTheTagsAndASourceOnItsRowOnly() {
        let needed = VMImageSourceNeeded(
            xcode: "27D5", xcodeVersion: "27.3", xcodeBuild: "27D5", tag: "27.3-beta-2", repository: "ghcr.io/c/x", tags: ["27", "27.2"])
        let shown = rows(VMImageState(tart: true, images: [], currentBuild: "27C5050", sourceNeeded: needed))
        #expect(shown.xcodeRows[0].sourceRequest == VMImagePresentation.SourceRequest(
            xcode: "27D5", repository: "ghcr.io/c/x", tags: ["27", "27.2"], suggestedTag: nil, missingTag: "27.3-beta-2"))
        #expect(shown.xcodeRows[0].action == .retry)
        #expect(shown.xcodeRows[1].sourceRequest == nil && shown.xcodeRows[1].action == .setUp)
        // Gone once a setup runs.
        var running = VMImageState(tart: true, images: [], currentBuild: "27C5050", setup: VMImageProgress(xcode: "27D5"))
        running.sourceNeeded = needed
        #expect(rows(running).xcodeRows[0].sourceRequest == nil)
    }

    @Test func noTagsReadableLeavesOnlyTheSourceField() {
        let needed = VMImageSourceNeeded(xcodeVersion: "26.4", xcodeBuild: "26E1", repository: "r", tags: [])
        let request = rows(VMImageState(tart: true, images: [], currentBuild: "26E1", sourceNeeded: needed)).xcodeRows[2].sourceRequest
        #expect(request?.tags == [] && request?.suggestedTag == nil)
    }

    @Test func onlyTheXcodesOwnTagIsPickedAtFirst() {
        // Another Xcode's tag fails the guest check only after the whole pull: nothing is picked for it.
        let listed = VMImageSourceNeeded(xcodeVersion: "26.4", xcodeBuild: "26E1", tag: "26.4", repository: "r", tags: ["26.3", "26.4", "27"])
        #expect(VMImagePresentation.SourceRequest(listed).suggestedTag == "26.4")
        let unlisted = VMImageSourceNeeded(xcodeVersion: "26.4", xcodeBuild: "26E1", tag: "26.4", repository: "r", tags: ["26.3", "27-beta-6"])
        #expect(VMImagePresentation.SourceRequest(unlisted).suggestedTag == nil)
    }

    @Test func aSourceRequestNoRowClaimsShowsOnItsOwn() {
        let needed = VMImageSourceNeeded(xcode: "25.1", xcodeVersion: "25.1", xcodeBuild: "25A1", repository: "r", tags: ["25"])
        let state = VMImageState(tart: true, images: [], currentBuild: "27C5050", sourceNeeded: needed)
        #expect(rows(state).unclaimedSourceRequest?.xcode == "25A1")
        #expect(rows(state).xcodeRows.allSatisfy { $0.sourceRequest == nil })
        // Without the list, the active Xcode's refusal too.
        #expect(rows(state, nil).unclaimedSourceRequest?.repository == "r")
        // A row's own: not again on its own.
        let own = VMImageSourceNeeded(xcodeVersion: "26.4", xcodeBuild: "26E1", repository: "r", tags: [])
        #expect(rows(VMImageState(tart: true, images: [], currentBuild: "26E1", sourceNeeded: own)).unclaimedSourceRequest == nil)
        var running = state
        running.setup = VMImageProgress(step: "s")
        #expect(rows(running).unclaimedSourceRequest == nil)
    }

    @Test func anXcodeWithoutABuildOrTwiceIsOneRowAtMost() {
        let noBuild = XcodeInstall(path: "/Applications/Xcode-copy.app", version: "26.1", build: "")
        let copy = XcodeInstall(path: "/Users/me/Downloads/Xcode.app", version: "27.2", build: "27C5050")
        let shown = rows(VMImageState(tart: true, images: [], currentBuild: "27C5050"), [copy, noBuild] + Self.installs)
        #expect(shown.xcodeRows.map(\.id) == ["27D5", "27C5050", "26E1"])
        // The selected copy wins.
        #expect(shown.xcodeRows[1].isDefault)
    }

    @Test(arguments: [
        ("27", "", "ghcr.io/c/x:27"), ("27", "  ghcr.io/o/y:1 ", "ghcr.io/o/y:1"), (nil, "", nil), (nil, "-x", nil),
        ("27", "a b", nil), (nil, String(repeating: "r", count: 257), nil), (nil, "r:\u{7F}", nil),
    ] as [(String?, String, String?)])
    func theRetrysSource(tag: String?, typed: String, source: String?) {
        let request = VMImagePresentation.SourceRequest(
            xcode: "27A1", repository: "ghcr.io/c/x", tags: ["27"], suggestedTag: "27", missingTag: nil)
        #expect(request.source(tag: tag, typed: typed) == source)
    }

    @Test func withoutTartOrAListThereAreNoRows() {
        #expect(rows(VMImageState(tart: false, images: [], currentBuild: "27C5050")).xcodeRows.isEmpty)
        #expect(rows(VMImageState(tart: true, images: [Self.old], currentBuild: "27A1"), nil).xcodeRows.isEmpty)
        #expect(rows(VMImageState()).xcodeRows.isEmpty)
        // No list: the images are all "other" (today's section).
        #expect(rows(VMImageState(tart: true, images: [Self.old], currentBuild: "27A1"), nil).otherImages.map(\.build) == ["26A1"])
        #expect(rows(VMImageState(tart: true, images: [Self.old], currentBuild: "27A1"), nil).usesXcodeRows == false)
        #expect(rows(VMImageState(tart: true, images: [], currentBuild: "27A1"), []).usesXcodeRows)
    }

    @Test func aSetUpNoRowClaimsKeepsTheStatusLineAndItsCancel() {
        let gone = VMImageState(tart: true, images: [], currentBuild: "27C5050", setup: VMImageProgress(xcode: "25A1"))
        let shown = rows(gone)
        #expect(shown.xcodeRows.allSatisfy { $0.action == nil })
        #expect(shown.showsStatus)
        #expect(!rows(VMImageState(tart: true, images: [], currentBuild: "27C5050", setup: VMImageProgress(xcode: "27D5"))).showsStatus)
        #expect(!rows(VMImageState(tart: true, images: [], currentBuild: "27C5050")).showsStatus)
        #expect(rows(VMImageState(tart: false, images: [], currentBuild: "27C5050")).showsStatus)
        #expect(rows(VMImageState(tart: true, images: [], currentBuild: "27C5050"), nil).showsStatus)
    }
}
