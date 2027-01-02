import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

private struct Refusal: Error {}

/// A fake host: `/h` holds `shop` (repositories `api`, `docs`, `web`), `plain`, `Documents` (guarded, holds `notes`) and `app`, a repository.
@MainActor private final class OfferFakes {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let main = SpaceID(host: host, local: "main")
    nonisolated static let side = SpaceID(host: host, local: "side")
    var browsed = 0
    let clock = ManualClock()
    var asked: [String] = []
    var added: [String] = []
    var shown: [String] = []
    var fails = false
    var refused: Set<String> = []
    /// Set while a lookup is parked.
    var parked: CheckedContinuation<Void, Never>?
    var park = false

    /// `first`: the folder listed first, which comes up selected.
    func draft(first: String = "app") async -> AddProjectDraft {
        let offer = RepositoryOffer(clock: clock, debounce: .milliseconds(100)) { [self] folder, opened in
            asked.append("\(folder) in \(opened ?? "nil")")
            if park { await withCheckedContinuation { parked = $0 } }
            if fails { throw Refusal() }
            switch folder {
            case "/h/shop": return HostRepositories(path: folder, names: ["api", "docs", "web"])
            case "/h/Documents": return opened == folder ? HostRepositories(path: folder, names: ["notes"]) : HostRepositories(path: folder, unchecked: true)
            default: return HostRepositories(path: folder)
            }
        }
        let draft = AddProjectDraft(
            hostName: "This Mac", isLocal: true,
            placement: ProjectPlacement(spaces: { [SidebarSpace(id: Self.main, name: "Main"), SidebarSpace(id: Self.side, name: "Side")] }, suggested: { Self.main }, defaultFolder: { _ in Self.home }),
            browse: { [self] _, _ in
                browsed += 1
                var home = Self.home
                home.entries.sort { $0.name == first && $1.name != first }
                return home
            },
            add: { [self] path, _ in
                added.append(path)
                return Self.project(path)
            },
            existing: { _ in nil }, offer: offer,
            addSeveral: { [self] paths, space in
                #expect(space == Self.main)
                var result = AddedProjects()
                for path in paths {
                    if refused.contains(path) {
                        result.failures.append(AddedProjects.Failure(path: path, error: Refusal()))
                    } else {
                        added.append(path)
                        result.projects.append(Self.project(path))
                    }
                }
                return result
            })
        draft.onAdded = { [self] in shown.append($0.path) }
        await draft.start()
        return draft
    }

    nonisolated static let home = HostDirectory(
        path: "/h", home: "/h", parent: "/",
        entries: [HostEntry(name: "app", isRepo: true), HostEntry(name: "Documents"), HostEntry(name: "plain"), HostEntry(name: "shop")],
        places: ["/h"], projectFolders: [])

    nonisolated static func project(_ path: String) -> Project {
        Project(id: ProjectID(host: host, local: path), name: path, path: path, isGitRepository: true)
    }

    /// Picks `name` and lets the lookup run.
    func pick(_ name: String, in draft: AddProjectDraft) async {
        let before = asked.count
        draft.browser.selection = name
        await clock.waitForSleepers(1)
        clock.advance(by: .milliseconds(100))
        #expect(await waitFor { self.asked.count > before })
    }
}

/// The repositories in the folder picked (#1727).
@MainActor @Suite(.timeLimit(.minutes(1))) struct RepositoryOfferTests {
    @Test func allAreSelectedAndReturnAddsThem() async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        #expect(!draft.offersRepositories && draft.primaryTitle == "Add", "a repository is added as it always was")
        await fakes.pick("shop", in: draft)
        #expect(await waitFor { draft.offersRepositories })
        #expect(draft.offer?.selected == ["api", "docs", "web"])
        #expect(draft.addTitle == "Add 3 Projects" && draft.primaryTitle == "Add 3 Projects")
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/shop/api", "/h/shop/docs", "/h/shop/web"])
        #expect(fakes.asked == ["/h/shop in /h"], "a repository isn't looked into")
    }

    @Test func onlyTheSelectedOnesAreAdded() async throws {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        await fakes.pick("shop", in: draft)
        #expect(await waitFor { draft.offersRepositories })
        let offer = try #require(draft.offer)
        offer.selectAll(false)
        #expect(!draft.canAdd && draft.primaryTitle == nil)
        #expect(await !draft.commit())
        #expect(fakes.added.isEmpty)
        offer.select("docs", true)
        #expect(draft.addTitle == "Add 1 Project")
        offer.selectAll(true)
        offer.select("docs", false)
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/shop/api", "/h/shop/web"])
    }

    /// Also with nothing selected.
    @Test func theFolderCanBeAddedAsOne() async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        await fakes.pick("shop", in: draft)
        #expect(await waitFor { draft.offersRepositories })
        draft.offer?.selectAll(false)
        #expect(await draft.addFolder())
        #expect(fakes.added == ["/h/shop"] && fakes.shown == ["/h/shop"])
    }

    /// ↵ before the daemon answered: it is asked at once, and the offer shows instead of the folder being added.
    @Test func anEarlyReturnShowsTheOfferFirst() async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        draft.browser.selection = "shop"
        #expect(draft.addTitle == "Add “shop”")
        #expect(await !draft.commit())
        #expect(draft.offersRepositories && !draft.isAdding && fakes.added.isEmpty)
        #expect(await draft.commit())
        #expect(fakes.added.count == 3)
    }

    @Test func anEarlyReturnAddsAFolderThatHoldsNone() async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        draft.browser.selection = "plain"
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/plain"])
    }

    @Test func goingElsewhereDuringAnEarlyReturnAddsNothing() async {
        let fakes = OfferFakes()
        fakes.park = true
        let draft = await fakes.draft()
        draft.browser.selection = "plain"
        let commit = Task { await draft.commit() }
        #expect(await waitFor { fakes.parked != nil })
        #expect(draft.isAdding && !draft.canAdd)
        draft.browser.selection = "app"
        fakes.parked?.resume()
        #expect(await !commit.value)
        #expect(fakes.added.isEmpty && !draft.offersRepositories && !draft.isAdding)
    }

    /// The lookup can take seconds: leaving the step meanwhile means the folder isn't wanted.
    @Test(arguments: [true, false]) func leavingDuringAnEarlyReturnAddsNothing(closes: Bool) async {
        let fakes = OfferFakes()
        fakes.park = true
        let draft = await fakes.draft()
        draft.browser.selection = "plain"
        let commit = Task { await draft.commit() }
        #expect(await waitFor { fakes.parked != nil })
        if closes { draft.isShown = { false } } else { draft.tab = .new }
        fakes.parked?.resume()
        #expect(await !commit.value)
        #expect(fakes.added.isEmpty && fakes.shown.isEmpty)
    }

    /// The folder came up by itself, but the person chose among its repositories.
    @Test(arguments: [false, true]) func pickingASpaceKeepsTheRepositoriesChosen(touches: Bool) async throws {
        let fakes = OfferFakes()
        let draft = await fakes.draft(first: "shop")
        #expect(draft.browser.selection == "shop" && !draft.browser.personMoved)
        #expect(await !draft.commit())
        let offer = try #require(draft.offer)
        if touches { offer.select("docs", false) }
        await draft.choose(space: OfferFakes.side)
        #expect(fakes.browsed == (touches ? 1 : 2))
        #expect(offer.selected == (touches ? ["api", "web"] : ["api", "docs", "web"]))
    }

    /// macOS guards Documents: nothing is known until ↵ says the person means it.
    @Test func aGuardedFolderIsLookedIntoOnReturn() async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        await fakes.pick("Documents", in: draft)
        #expect(!draft.offersRepositories)
        #expect(await !draft.commit())
        #expect(draft.addTitle == "Add 1 Project" && fakes.added.isEmpty)
        #expect(fakes.asked == ["/h/Documents in /h", "/h/Documents in /h/Documents"])
    }

    @Test func aFailedLookupLeavesAddAsItWas() async {
        let fakes = OfferFakes()
        fakes.fails = true
        let draft = await fakes.draft()
        draft.browser.selection = "shop"
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/shop"] && draft.error == nil)
    }

    @Test func anotherFolderDropsTheOfferAndALateAnswer() async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        await fakes.pick("shop", in: draft)
        #expect(await waitFor { draft.offersRepositories })
        draft.offer?.select("api", false)
        draft.browser.selection = "app"
        #expect(!draft.offersRepositories && draft.addTitle == "Add “app”")
        fakes.park = true
        await fakes.pick("shop", in: draft)
        #expect(await waitFor { fakes.parked != nil })
        draft.browser.selection = "plain"
        fakes.parked?.resume()
        #expect(await staysFalse(for: .milliseconds(50)) { draft.offersRepositories })
    }

    @Test func oneThatIsRefusedStaysOnOffer() async {
        let fakes = OfferFakes()
        fakes.refused = ["/h/shop/docs"]
        let draft = await fakes.draft()
        await fakes.pick("shop", in: draft)
        #expect(await waitFor { draft.offersRepositories })
        #expect(await !draft.commit())
        #expect(draft.offer?.names == ["docs"] && draft.addTitle == "Add 1 Project")
        #expect(draft.error?.hasPrefix("Couldn’t add “docs”.") == true)
        fakes.refused = []
        #expect(await draft.commit())
        #expect(draft.error == nil)
        #expect(fakes.added == ["/h/shop/api", "/h/shop/web", "/h/shop/docs"])
    }

    @Test func wording() {
        #expect(RepositoryOfferText.title(folder: "shop", names: ["api"]) == "“shop” isn’t a repository, but “api” in it is.")
        #expect(RepositoryOfferText.title(folder: "shop", names: ["api", "web"]) == "“shop” isn’t a repository, but it holds repositories.")
        #expect(RepositoryOfferText.consequence(count: 1, isPartial: false) == "Add it as its own project to get worktrees and diffs.")
        #expect(RepositoryOfferText.consequence(count: 2, isPartial: true)
            == "Add them as separate projects to get worktrees and diffs. There may be more than are listed.")
        func failure(_ names: [String]) -> String? {
            RepositoryOfferText.failure(AddedProjects(failures: names.map { AddedProjects.Failure(path: "/h/\($0)", error: Refusal()) }))
        }
        #expect(failure([]) == nil)
        #expect(failure(["a", "b"])?.hasPrefix("Couldn’t add “a” and “b”.") == true)
        #expect(failure(["a", "b", "c", "d"])?.hasPrefix("Couldn’t add 4 projects.") == true)
    }
}

#if os(macOS)
/// The offer in the footer as the Mac and iOS draw it. Its clicks: `AddProjectUITests` (Mac), `PaletteFormsUITests` (iOS).
@MainActor @Suite(.timeLimit(.minutes(1))) struct RepositoryOfferViewHostedTests {
    private func height(_ view: some View) -> CGFloat {
        let hosting = NSHostingView(rootView: view.frame(width: 400))
        let window = TestWindow(width: 400, height: 500)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        defer { window.contentView = nil }
        return hosting.fittingSize.height
    }

    @Test func manyRepositoriesScrollInsteadOfTakingTheListsRoom() async {
        func offer(_ count: Int) async -> RepositoryOffer {
            let offer = RepositoryOffer { folder, _ in
                HostRepositories(path: folder, names: (0..<count).map { "a-repository-\($0)" }, isPartial: count == 50)
            }
            offer.follow("/h/shop", opened: nil)
            await offer.confirm()
            return offer
        }
        func height(_ count: Int) async -> CGFloat {
            self.height(RepositoryOfferView(offer: await offer(count), folder: "shop", isAdding: false) {})
        }
        let one = await height(1), six = await height(6), fifty = await height(50)
        #expect(one > 0 && six > one)
        #expect(fifty < 260, "\(fifty)")
    }

    @Test(arguments: [PaletteGeometry.mac, .touch])
    func theStepDrawsIt(geometry: PaletteGeometry) async {
        let fakes = OfferFakes()
        let draft = await fakes.draft()
        draft.browser.selection = "shop"
        #expect(await !draft.commit())
        #expect(draft.offersRepositories)
        #expect(height(AddProjectView(draft: draft) { _ in }.environment(\.paletteGeometry, geometry)) > 0)
    }
}
#endif
