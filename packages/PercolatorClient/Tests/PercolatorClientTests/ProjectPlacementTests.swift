import Foundation
import PercolatorProtocol
import Testing
@testable import PercolatorClient

/// A project's space and location in Add Project (#1725).
@MainActor @Suite(.timeLimit(.minutes(1))) struct ProjectPlacementTests {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let main = SpaceID(host: host, local: "main")
    nonisolated static let work = SpaceID(host: host, local: "work")

    @MainActor final class Host {
        var spaces = [SidebarSpace(id: main, name: "Main"), SidebarSpace(id: work, name: "Work")]
        var suggested: SpaceID? = main
        var asked: [SpaceID?] = []
        var failure: (any Error)?
        /// The space whose answer waits for `release`.
        var slow: SpaceID?
        var parked: CheckedContinuation<Void, Never>?

        func folder(_ space: SpaceID?) async throws -> HostDirectory {
            asked.append(space)
            if let slow, slow == space { await withCheckedContinuation { parked = $0 } }
            if let failure { throw failure }
            let path = space == work ? "/h/Work" : "/h/Code"
            return HostDirectory(path: path, home: "/h", parent: "/h", entries: [], places: [], projectFolders: [])
        }

        func placement(at location: String? = nil) -> ProjectPlacement {
            ProjectPlacement(spaces: { self.spaces }, suggested: { self.suggested }, suggestedLocation: location, defaultFolder: { try await self.folder($0) })
        }
    }

    @Test func theSuggestedSpaceStandsUntilThePersonPicksOne() async {
        let host = Host()
        let placement = host.placement()
        #expect(placement.space == Self.main)
        #expect(placement.choices.map(\.id) == [Self.main, Self.work])
        #expect(await placement.choose(space: Self.work))
        #expect(placement.space == Self.work)
        #expect(await !placement.choose(space: Self.work), "the same space changes nothing")
        #expect(await !placement.choose(space: SpaceID(host: Self.host, local: "gone")))
        #expect(placement.space == Self.work)
        #expect(host.asked.isEmpty, "no location is needed for a folder that exists")
    }

    @Test func oneSpaceOrNoneOffersNoChoice() {
        let host = Host()
        host.spaces.removeLast()
        #expect(host.placement().choices.isEmpty)
        #expect(host.placement().space == Self.main)
        host.spaces = []
        host.suggested = nil
        #expect(host.placement().choices.isEmpty)
        #expect(host.placement().space == nil)
    }

    @Test func aPickedSpaceDeletedMeanwhileGivesWayToTheSuggestedOne() async {
        let host = Host()
        let placement = host.placement()
        await placement.choose(space: Self.work)
        host.spaces.removeLast()
        #expect(placement.space == Self.main)
    }

    @Test func theLocationFollowsTheSpaceUntilThePersonChoosesOne() async {
        let host = Host()
        let placement = host.placement()
        await placement.loadLocation()
        await placement.loadLocation()
        #expect(placement.location == "/h/Code" && placement.home == "/h")
        #expect(host.asked == [Self.main], "asked once")
        await placement.choose(space: Self.work)
        #expect(placement.location == "/h/Work")
        placement.choose(location: "/elsewhere")
        #expect(placement.isLocationChosen)
        await placement.choose(space: Self.main)
        #expect(placement.space == Self.main)
        #expect(placement.location == "/elsewhere")
        #expect(host.asked == [Self.main, Self.work])
    }

    @Test func aLateAnswerNeverReplacesANewerSpaceOrChoice() async {
        let host = Host()
        host.slow = Self.main
        let placement = host.placement()
        let first = Task { await placement.loadLocation() }
        #expect(await waitFor { host.parked != nil })
        await placement.choose(space: Self.work)
        host.parked?.resume()
        await first.value
        #expect(placement.location == "/h/Work")

        host.parked = nil
        let second = Task { await placement.choose(space: Self.main) }
        #expect(await waitFor { host.parked != nil })
        placement.choose(location: "/mine")
        host.parked?.resume()
        _ = await second.value
        #expect(placement.location == "/mine")
    }

    @Test func aFailureIsShownAndAskedAgain() async {
        let host = Host()
        host.failure = ProtocolError(code: .internalError, message: "no")
        let placement = host.placement()
        await placement.loadLocation()
        #expect(placement.locationError != nil && placement.location == nil)
        host.failure = nil
        await placement.loadLocation()
        #expect(placement.locationError == nil && placement.location == "/h/Code")
    }

    /// #1732: an agent's location belongs to the space it came with; only the person's own choice outlives a change of space.
    @Test func aSuggestedLocationGoesWithItsSpace() async {
        let host = Host()
        let placement = host.placement(at: "/h/Agents")
        await placement.loadLocation()
        #expect(placement.location == "/h/Agents" && !placement.isLocationChosen && !placement.isLocating && host.asked.isEmpty)
        await placement.choose(space: Self.work)
        #expect(placement.location == "/h/Work")
        await placement.choose(space: Self.main)
        #expect(placement.location == "/h/Agents")
        placement.choose(location: "/h/Mine")
        await placement.choose(space: Self.work)
        #expect(placement.location == "/h/Mine")
    }

    /// #1732: what another device allowed is taken over, before or after this one loaded, unless the person chose here.
    @Test func whatAnotherDeviceSettledOnIsTakenOver() async {
        let host = Host()
        let early = host.placement()
        early.adopt(space: Self.work, location: "/h/Theirs")
        #expect(early.space == Self.work && early.location == nil)
        await early.loadLocation()
        #expect(early.location == "/h/Theirs" && host.asked.isEmpty)

        let shown = host.placement()
        await shown.loadLocation()
        shown.adopt(space: SpaceID(host: Self.host, local: "gone"), location: nil)
        #expect(shown.space == Self.main && shown.location == "/h/Code")
        shown.adopt(space: Self.work, location: "/h/Theirs")
        #expect(shown.space == Self.work && shown.location == "/h/Theirs" && !shown.isLocationChosen)
        await shown.choose(space: Self.main)
        #expect(shown.location == "/h/Code")
        shown.adopt(space: Self.work, location: "/h/Theirs")
        #expect(shown.space == Self.main && shown.location == "/h/Code", "the space was picked here")

        let chosen = host.placement()
        chosen.choose(location: "/h/Mine")
        chosen.adopt(space: Self.work, location: "/h/Theirs")
        #expect(chosen.space == Self.main && chosen.location == "/h/Mine")
    }
}
