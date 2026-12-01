import Foundation
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import Testing

/// iOS scenes (#1141): reports, claims (one active scene per request), the site-prompt gate and the busy rule.
@MainActor @Suite(.timeLimit(.minutes(1))) struct PersonApprovalScenesTests {
    typealias A = PersonApprovalFixtures
    static let studio = HostRef.remote("studio")
    let a = UUID()
    let b = UUID()

    @Test func reportsFeedTheWindowsAndAGoneSceneLeaves() {
        let scenes = PersonApprovalScenes()
        scenes.update(a, host: Self.studio, active: true, eligible: true)
        #expect(scenes.windows == [PersonApprovalWindow(host: Self.studio, active: true, eligible: true)])
        #expect(scenes.claim("r1", by: a))
        #expect(scenes.windows.first?.presenting == "r1")
        scenes.update(a, host: nil, active: false, eligible: false)
        #expect(scenes.windows.isEmpty)
        #expect(scenes.presenting(a) == nil)
    }

    @Test func aClaimIsOneActiveScenesAndANilClaimReleases() {
        let scenes = PersonApprovalScenes()
        scenes.update(a, host: Self.studio, active: true, eligible: true)
        scenes.update(b, host: Self.studio, active: true, eligible: true)
        #expect(scenes.claim("r1", by: a))
        #expect(!scenes.claim("r1", by: b), "the second scene to choose the request loses it")
        #expect(scenes.presenting(b) == nil)
        #expect(scenes.presented(besides: b) == ["r1"])
        #expect(scenes.presented(besides: a).isEmpty)
        #expect(scenes.claim(nil, by: a))
        #expect(scenes.claim("r1", by: b))
        #expect(!scenes.claim("r2", by: UUID()), "a scene that never reported claims nothing")
    }

    @Test func aSceneThatIsNoLongerActiveHoldsNoClaimOverOthers() {
        let scenes = PersonApprovalScenes()
        scenes.update(a, host: Self.studio, active: true, eligible: true)
        scenes.update(b, host: Self.studio, active: true, eligible: true)
        #expect(scenes.claim("r1", by: a))
        // A goes to the background with its sheet up: B may present the request (an answer in either closes both).
        scenes.update(a, host: Self.studio, active: false, eligible: true)
        #expect(scenes.presented(besides: b).isEmpty)
        #expect(scenes.claim("r1", by: b))
        #expect(scenes.presenting(a) == "r1", "its own sheet stays until resolved")
    }

    @Test func anotherHostDropsTheScenesClaim() {
        let scenes = PersonApprovalScenes()
        scenes.update(a, host: Self.studio, active: true, eligible: true)
        #expect(scenes.claim("r1", by: a))
        scenes.update(a, host: .remote("laptop"), active: true, eligible: true)
        #expect(scenes.presenting(a) == nil)
    }

    @Test func aSitePromptWaitsOnlyForThePersonRequestThisSceneShowsOrWillShow() {
        let scenes = PersonApprovalScenes()
        scenes.update(a, host: Self.studio, active: true, eligible: true)
        scenes.update(b, host: Self.studio, active: true, eligible: true)
        let pending = [A.request("r1")]
        #expect(scenes.blocksSitePrompt(scene: a, pending: pending, active: true, eligible: true, unverified: false))
        #expect(scenes.claim("r1", by: a))
        #expect(scenes.blocksSitePrompt(scene: a, pending: pending, active: true, eligible: false, unverified: false),
                "presented: blocks whatever else is up")
        #expect(!scenes.blocksSitePrompt(scene: b, pending: pending, active: true, eligible: true, unverified: false),
                "another scene shows it")
        #expect(!scenes.blocksSitePrompt(scene: b, pending: [], active: true, eligible: true, unverified: false))
        #expect(!scenes.blocksSitePrompt(scene: b, pending: [A.request("r2")], active: false, eligible: true, unverified: false))
        #expect(!scenes.blocksSitePrompt(scene: b, pending: [A.request("r2")], active: true, eligible: true, unverified: true))
    }

    @Test func aWindowBusyForASecondIsNoLongerEligible() {
        let now = Date(timeIntervalSince1970: 1_000)
        #expect(PersonApprovalScenes.eligible(true, busySince: nil, now: now))
        #expect(PersonApprovalScenes.eligible(true, busySince: now.addingTimeInterval(-0.9), now: now), "a sheet still dismissing")
        #expect(!PersonApprovalScenes.eligible(true, busySince: now.addingTimeInterval(-PersonApprovalScenes.busyGrace), now: now))
        #expect(!PersonApprovalScenes.eligible(false, busySince: nil, now: now))
    }
}
