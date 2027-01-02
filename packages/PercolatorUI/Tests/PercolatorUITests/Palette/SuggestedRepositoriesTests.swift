import Foundation
import PercolatorClient
import PercolatorProtocol
import SwiftUI
import Testing
@testable import PercolatorUI

private struct Refusal: Error {}

/// A fake host with `api` and `web` used with agents, and `notes` in a folder macOS guards.
@MainActor private final class SuggestionFakes {
    nonisolated static let host = HostID(rawValue: "mac")
    nonisolated static let main = SpaceID(host: host, local: "main")
    nonisolated static let side = SpaceID(host: host, local: "side")
    nonisolated static let now = Date(timeIntervalSince1970: 1_000_000)
    var asked: [Bool] = []
    var added: [String] = []
    var spaces: [SpaceID?] = []
    var refused: Set<String> = []
    var fails = false
    var isEmpty = false
    var unchecked = true
    /// macOS refuses when the person asks to look.
    var denied = false
    var parked: CheckedContinuation<Void, Never>?
    var park = false

    nonisolated static func repository(_ name: String, _ uses: [(ProviderID, Int)] = [(.claude, 2)], risk: FolderRisk? = nil) -> UsedRepository {
        UsedRepository(
            path: "/h/\(name)", uses: uses.map { UsedRepository.Use(provider: $0.0, conversations: $0.1, lastUsed: now.addingTimeInterval(-86_400)) }, risk: risk)
    }

    func suggestions() -> SuggestedRepositories {
        SuggestedRepositories(providerName: { $0.rawValue.capitalized }) { [self] includesGuarded in
            asked.append(includesGuarded)
            if park { await withCheckedContinuation { parked = $0 } }
            if fails { throw Refusal() }
            let known = isEmpty ? [] : [Self.repository("api"), Self.repository("web", risk: .iCloud)]
            return HostUsedRepositories(
                home: "/h", repositories: known + (includesGuarded ? [Self.repository("Documents/notes")] : []), unchecked: unchecked && (!includesGuarded || denied))
        }
    }

    func draft() async -> AddProjectDraft {
        let suggestions = suggestions()
        let draft = AddProjectDraft(
            hostName: "This Mac", isLocal: true,
            placement: ProjectPlacement(
                spaces: { [SidebarSpace(id: Self.main, name: "Main"), SidebarSpace(id: Self.side, name: "Side")] }, suggested: { Self.main },
                defaultFolder: { _ in Self.home }),
            browse: { _, _ in Self.home },
            add: { [self] path, _ in
                added.append(path)
                return Self.project(path)
            },
            existing: { _ in nil }, suggestions: suggestions,
            addSeveral: { [self] paths, space in
                spaces.append(space)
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
        await draft.start()
        let count = asked.count
        #expect(await waitFor { self.asked.count >= max(count, 1) })
        return draft
    }

    nonisolated static let home = HostDirectory(
        path: "/h", home: "/h", parent: "/", entries: [HostEntry(name: "app", isRepo: true)], places: ["/h"], projectFolders: [])

    nonisolated static func project(_ path: String) -> Project {
        Project(id: ProjectID(host: host, local: path), name: path, path: path, isGitRepository: true)
    }
}

/// Add Project's **Used with agents** (#1728).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SuggestedRepositoriesTests {
    /// Draws the folders first and selects nothing by itself.
    @Test func nothingIsSelectedOrAddedWithoutThePerson() async throws {
        let fakes = SuggestionFakes()
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        #expect(await waitFor { suggestions.isOffered })
        #expect(!draft.showsSuggestions && draft.browsesFolders && draft.addTitle == "Add “app”")
        suggestions.isShown = true
        #expect(draft.showsSuggestions && !draft.browsesFolders && suggestions.selected.isEmpty)
        #expect(!draft.canAdd && draft.addTitle == "Add" && draft.primaryTitle == nil)
        #expect(await !draft.commit())
        #expect(fakes.added.isEmpty && fakes.asked == [false])
    }

    @Test func returnAddsTheSelectedOnesToTheChosenSpace() async throws {
        let fakes = SuggestionFakes()
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        #expect(await waitFor { suggestions.isOffered })
        suggestions.isShown = true
        let (api, web) = (suggestions.repositories[0], suggestions.repositories[1])
        suggestions.select(web, true)
        #expect(draft.addTitle == "Add 1 Project" && draft.risk == .iCloud)
        suggestions.select(api, true)
        #expect(draft.primaryTitle == "Add 2 Projects")
        suggestions.select(web, false)
        #expect(draft.risk == nil)
        suggestions.select(web, true)
        await draft.choose(space: SuggestionFakes.side)
        #expect(suggestions.selected == [api, web], "another space keeps what was picked")
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/api", "/h/web"] && fakes.spaces == [SuggestionFakes.side])
        #expect(suggestions.repositories.isEmpty && !draft.canAdd)
    }

    @Test func oneThatIsRefusedStaysSelected() async throws {
        let fakes = SuggestionFakes()
        fakes.refused = ["/h/web"]
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        #expect(await waitFor { suggestions.isOffered })
        suggestions.isShown = true
        for repository in suggestions.repositories { suggestions.select(repository, true) }
        #expect(await !draft.commit())
        #expect(draft.error?.hasPrefix("Couldn’t add “web”.") == true)
        #expect(suggestions.selected.map(\.name) == ["web"])
        suggestions.isShown = false
        #expect(draft.error == nil, "it isn't about the folders")
        suggestions.isShown = true
        fakes.refused = []
        #expect(await draft.commit())
        #expect(draft.error == nil)
    }

    /// The button stays, with why nothing more is listed.
    @Test func aRefusalByMacOSIsSaid() async throws {
        let fakes = SuggestionFakes()
        fakes.denied = true
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        #expect(await waitFor { suggestions.isOffered })
        suggestions.isShown = true
        #expect(draft.error == nil)
        await suggestions.lookInGuarded()
        #expect(suggestions.hasUnchecked && draft.error == SuggestedRepositoriesText.denied)
        fakes.denied = false
        await suggestions.lookInGuarded()
        #expect(!suggestions.hasUnchecked && draft.error == nil)
    }

    /// Going to the folders adds what is picked there; the other tabs are as they were.
    @Test func theFoldersAreOneClickAway() async throws {
        let fakes = SuggestionFakes()
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        suggestions.isShown = true
        #expect(!draft.shows(.folder("/h")) && draft.shows(.suggestions))
        draft.tab = .new
        #expect(!draft.showsSuggestions && !draft.shows(.suggestions))
        draft.tab = .folder
        suggestions.isShown = false
        #expect(draft.browsesFolders)
        #expect(await draft.commit())
        #expect(fakes.added == ["/h/app"])
    }

    @Test(arguments: ["fails", "empty"]) func nothingToSuggestIsHidden(why: String) async {
        let fakes = SuggestionFakes()
        (fakes.fails, fakes.isEmpty, fakes.unchecked) = (why == "fails", true, false)
        let suggestions = fakes.suggestions()
        await suggestions.load()
        #expect(!suggestions.isOffered && suggestions.failure == nil)
    }

    /// Only the person's click looks into the folders macOS guards.
    @Test func guardedFoldersAreLookedIntoOnRequest() async throws {
        let fakes = SuggestionFakes()
        fakes.isEmpty = true
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        #expect(await waitFor { suggestions.isOffered })
        #expect(suggestions.hasUnchecked && suggestions.repositories.isEmpty && fakes.asked == [false])
        suggestions.isShown = true
        fakes.fails = true
        await suggestions.lookInGuarded()
        #expect(draft.error != nil && suggestions.hasUnchecked)
        (fakes.fails, fakes.isEmpty, fakes.park) = (false, false, true)
        let look = Task { await suggestions.lookInGuarded() }
        #expect(await waitFor { fakes.parked != nil })
        suggestions.select(suggestions.repositories.first ?? SuggestionFakes.repository("api"), true)
        #expect(suggestions.isLooking && !draft.canAdd, "the list is about to change")
        await suggestions.lookInGuarded()
        fakes.parked?.resume()
        await look.value
        #expect(fakes.asked == [false, true, true])
        #expect(!suggestions.hasUnchecked && suggestions.repositories.map(\.name) == ["api", "web", "notes"])
        #expect(draft.error == nil && suggestions.selected.map(\.name) == ["api"] && draft.canAdd)
    }

    @Test func wording() {
        typealias Words = SuggestedRepositoriesText
        let name: (ProviderID) -> String = { $0.rawValue.capitalized }
        let both = SuggestionFakes.repository("app", [(.codex, 3), (.claude, 1)]), one = SuggestionFakes.repository("app", [(.codex, 1)])
        #expect(Words.title([both], name: name) == "Repositories used with Claude and Codex")
        #expect(Words.title([one], name: name) == "Repositories used with Codex")
        #expect(Words.title([], name: name) == "Repositories used with agents")
        #expect(Words.detail(both, now: SuggestionFakes.now, name: name) == "Codex and Claude · 4 conversations · yesterday")
        #expect(Words.detail(one, now: SuggestionFakes.now, name: name) == "Codex · 1 conversation · yesterday")
        #expect(Words.detail(one, now: .distantPast, name: name) == "Codex · 1 conversation · now", "the host's clock is ahead")
        #expect(Words.count(1) == "1 repository" && Words.count(2) == "2 repositories")
        #expect(Words.unchecked(hostName: "Studio").hasSuffix("on Studio."))
    }
}

#if os(macOS)
/// The step as the Mac and iOS draw it. Its clicks: `AddProjectUITests` (Mac), `PaletteFormsUITests` (iOS).
@MainActor @Suite(.timeLimit(.minutes(1))) struct SuggestedRepositoriesViewHostedTests {
    @Test(arguments: [PaletteGeometry.mac, .touch], [false, true])
    func theStepDrawsThem(geometry: PaletteGeometry, isEmpty: Bool) async throws {
        let fakes = SuggestionFakes()
        (fakes.isEmpty, fakes.unchecked) = (isEmpty, !isEmpty)
        let draft = await fakes.draft()
        let suggestions = try #require(draft.suggestions)
        suggestions.isShown = true
        #expect(await waitFor { suggestions.repositories.isEmpty == isEmpty })
        let hosting = NSHostingView(rootView: AddProjectView(draft: draft) { _ in }.environment(\.paletteGeometry, geometry).frame(width: 640, height: 400))
        let window = TestWindow(width: 640, height: 400)
        window.contentView = hosting
        defer { window.contentView = nil }
        hosting.layoutSubtreeIfNeeded()
        #expect(hosting.fittingSize.height > 0)
    }
}
#endif
