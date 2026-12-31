import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// #1666: when a woken tab's last view shows and goes.
@MainActor @Suite(.timeLimit(.minutes(1))) struct BrowserSleepCoverTests {
    private static let picture = Data([1, 2])

    @MainActor private final class Rig {
        let gate = SleepGate()
        let cover: BrowserSleepCover
        var fetches = 0

        init() { cover = BrowserSleepCover(sleep: gate.sleeper) }

        func follow(asleep: Bool = false, loading: Bool = false, pageShows: Bool = false, failed: Bool = false) {
            cover.follow(asleep: asleep, loading: loading, pageShows: pageShows, failed: failed) {
                self.fetches += 1
                return BrowserSleepCoverTests.picture
            }
        }

        func covered() async {
            follow(asleep: true)
            await waitUntil { self.cover.picture == BrowserSleepCoverTests.picture }
        }
    }

    @Test func aTabThatNeverSleptFetchesNothing() async {
        let rig = Rig()
        rig.follow(loading: true)
        rig.follow(loading: true, pageShows: true)
        rig.follow(pageShows: true)
        #expect(rig.fetches == 0 && rig.cover.picture == nil && rig.cover.timer == nil)
    }

    @Test func thePictureStaysUntilThePageShowsAndHasLoaded() async {
        let rig = Rig()
        await rig.covered()
        rig.follow(asleep: true)
        rig.follow(loading: true)
        rig.follow(loading: true, pageShows: true)
        #expect(rig.cover.picture != nil && rig.fetches == 1)
        rig.follow(pageShows: true)
        #expect(rig.cover.picture == nil && rig.cover.timer == nil)
    }

    @Test func aPageLoadedBeforeItsVideoKeepsThePictureUntilTheVideo() async {
        let rig = Rig()
        await rig.covered()
        rig.follow()
        #expect(rig.cover.picture != nil)
        rig.follow(pageShows: true)
        #expect(rig.cover.picture == nil)
    }

    @Test func aFailureTakesThePictureAway() async {
        let rig = Rig()
        await rig.covered()
        rig.follow(asleep: true, failed: true)
        #expect(rig.cover.picture == nil)
    }

    @Test func aPageThatNeverFinishesLoadingShowsAfterTheLimit() async {
        let rig = Rig()
        await rig.covered()
        rig.follow(loading: true, pageShows: true)
        let timer = rig.cover.timer
        #expect(rig.cover.picture != nil && timer != nil)
        rig.gate.release()
        await timer?.value
        #expect(rig.cover.picture == nil)
    }

    @Test func anAnswerAfterThePageLoadedIsDropped() async {
        let cover = BrowserSleepCover()
        let (stream, answer) = AsyncStream.makeStream(of: Data.self)
        var asked = false, returned = false
        cover.follow(asleep: true, loading: false, pageShows: false, failed: false) {
            asked = true
            defer { returned = true }
            for await data in stream { return data }
            return Self.picture
        }
        await waitUntil { asked }
        cover.follow(asleep: false, loading: false, pageShows: true, failed: false) { nil }
        answer.yield(Self.picture)
        await waitUntil { returned }
        #expect(cover.picture == nil)
    }

    @Test func aTabThatSleepsAgainShowsItsNewPicture() async {
        let rig = Rig()
        await rig.covered()
        rig.follow(pageShows: true)
        await rig.covered()
        #expect(rig.fetches == 2)
    }

    /// #1707.
    @Test func aHostThatDoesNotKnowTheIssueSectionHidesItsRow() {
        func host(_ on: Bool?) -> HostSettings { HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserIssueSection: on) }
        #expect(BrowserIssueSectionSetting.isOn(nil) == nil && BrowserIssueSectionSetting.isOn(host(nil)) == nil)
        #expect(BrowserIssueSectionSetting.isOn(host(false)) == false && BrowserIssueSectionSetting.isOn(host(true)) == true)
        #expect(!BrowserIssueSectionSetting.title.isEmpty && !BrowserIssueSectionSetting.detail.isEmpty)
    }

    @Test func aHostThatDoesNotKnowTheSettingHidesTheRow() {
        func host(_ on: Bool?) -> HostSettings { HostSettings(autoName: .init(enabled: true, model: []), xcslotShims: true, browserSleepTabs: on) }
        #expect(BrowserSleepSetting.isOn(nil) == nil && BrowserSleepSetting.isOn(host(nil)) == nil)
        #expect(BrowserSleepSetting.isOn(host(false)) == false && BrowserSleepSetting.isOn(host(true)) == true)
        // The description sends people to the menu item by its name.
        #expect(BrowserSleepSetting.detail.contains(BrowserSleepSetting.keepAwakeTitle))
        #expect([BrowserSleepSetting.title, BrowserSleepSetting.section].allSatisfy { !$0.isEmpty })
    }

    // MARK: Memory limit (#1675)

    private static func limits(_ limit: Int?, auto: Int? = 8, sleeps: Bool? = true) -> BrowserMemoryLimitPicker? {
        BrowserMemoryLimitPicker(HostSettings(
            autoName: .init(enabled: true, model: []), xcslotShims: true, browserSleepTabs: sleeps, browserMemoryLimitGB: limit, browserMemoryLimitAutoGB: auto))
    }

    @Test func theMemoryLimitListsAutomaticTheSizesAndNoLimit() throws {
        let picker = try #require(Self.limits(nil))
        #expect(picker.selection == .automatic)
        #expect(picker.choices == [.automatic, .gigabytes(2), .gigabytes(4), .gigabytes(8), .gigabytes(16), .noLimit])
        #expect(picker.choices.map(picker.label) == ["Automatic (8 GB)", "2 GB", "4 GB", "8 GB", "16 GB", "No limit"])
        #expect(try #require(Self.limits(0)).selection == .noLimit)
        #expect(!BrowserMemoryLimitPicker.title.isEmpty && !BrowserMemoryLimitPicker.detail.isEmpty)
        #expect(try #require(Self.limits(16)).selection == .gigabytes(16))
    }

    @Test func aLimitWrittenByHandIsListedInOrder() throws {
        let picker = try #require(Self.limits(6))
        #expect(picker.selection == .gigabytes(6))
        #expect(picker.choices == [.automatic, .gigabytes(2), .gigabytes(4), .gigabytes(6), .gigabytes(8), .gigabytes(16), .noLimit])
    }

    @Test func theMemoryLimitHidesWhileTabsDontSleepOrTheHostIsOlder() {
        #expect(Self.limits(4) != nil)
        #expect(Self.limits(4, sleeps: false) == nil && Self.limits(nil, auto: nil) == nil && BrowserMemoryLimitPicker(nil) == nil)
    }

    @Test func pickingAMemoryLimitWritesIt() {
        #expect(BrowserMemoryLimitPicker.value(.automatic) == .unset)
        #expect(BrowserMemoryLimitPicker.value(.noLimit) == .int(0))
        #expect(BrowserMemoryLimitPicker.value(.gigabytes(4)) == .int(4))
    }
}
