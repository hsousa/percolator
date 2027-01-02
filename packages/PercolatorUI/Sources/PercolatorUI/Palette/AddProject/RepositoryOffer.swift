import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// The repositories in the folder Add Project is about to add, when that folder isn't one (#1727): each could be a project
/// of its own, and all are selected. Follows the browser's target; the daemon looks (`host.repositories`).
@MainActor @Observable
public final class RepositoryOffer {
    /// (folder, opened) -> `DaemonStore.repositories`.
    public typealias Find = @MainActor @Sendable (String, String?) async throws -> HostRepositories

    /// The folder looked into; nil when the target is a repository or nothing.
    private(set) var folder: String?
    private var answer: HostRepositories?
    private var deselected: Set<String> = []
    /// The person chose among the repositories.
    private(set) var isTouched = false

    @ObservationIgnored private let find: Find
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private let debounce: Duration
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var lookupID = 0

    public init(clock: any Clock<Duration> = ContinuousClock(), debounce: Duration = .milliseconds(100), find: @escaping Find) {
        self.clock = clock
        self.debounce = debounce
        self.find = find
    }

    isolated deinit { pending?.cancel() }

    /// The repositories on offer, in Finder order; none while the daemon hasn't answered.
    var names: [String] { answer?.names ?? [] }
    var isPartial: Bool { answer?.isPartial == true }
    var selected: [String] { names.filter { !deselected.contains($0) } }
    var selectedPaths: [String] { selected.map(path(of:)) }
    /// The daemon looked into the folder, so adding it hides nothing from the person.
    var isSettled: Bool { answer.map { !$0.unchecked } ?? false }

    func isSelected(_ name: String) -> Bool { !deselected.contains(name) }

    func select(_ name: String, _ isSelected: Bool) {
        isTouched = true
        if isSelected { deselected.remove(name) } else { deselected.insert(name) }
    }

    func selectAll(_ isSelected: Bool) {
        isTouched = true
        deselected = isSelected ? [] : Set(names)
    }

    /// The browser's target is `folder` now, in the folder `opened`. Asked once it settles: arrows run through a long list.
    func follow(_ folder: String?, opened: String?) {
        guard folder != self.folder else { return }
        pending?.cancel()
        lookupID += 1
        (self.folder, answer, deselected, isTouched) = (folder, nil, [], false)
        guard let folder else { return }
        let clock = clock, debounce = debounce
        pending = Task { [weak self] in
            do { try await clock.sleep(for: debounce) } catch { return }
            await self?.look(into: folder, opened: opened)
        }
    }

    /// The person confirmed the folder: asks now if the daemon hasn't answered, or hasn't looked since macOS guards the
    /// folder. A lookup that fails leaves nothing on offer.
    func confirm() async {
        guard let folder, !isSettled else { return }
        pending?.cancel()
        await look(into: folder, opened: folder)
    }

    /// The projects at `paths` are added: the rest stays on offer.
    func remove(paths: Set<String>) {
        let left = names.filter { !paths.contains(path(of: $0)) }
        answer?.names = left
    }

    private func look(into folder: String, opened: String?) async {
        lookupID += 1
        let id = lookupID
        let found = try? await find(folder, opened)
        guard id == lookupID else { return }
        answer = found
    }

    private func path(of name: String) -> String {
        let folder = answer?.path ?? ""
        return folder == "/" ? "/" + name : folder + "/" + name
    }
}

/// What Add Project says about a folder's repositories (#1727). Pure.
enum RepositoryOfferText {
    /// Repositories that already are projects are left out, so the names listed needn't be all it holds.
    static func title(folder: String, names: [String]) -> String {
        names.count == 1
            ? paletteText("“\(folder)” isn’t a repository, but “\(names[0])” in it is.")
            : paletteText("“\(folder)” isn’t a repository, but it holds repositories.")
    }

    static func consequence(count: Int, isPartial: Bool) -> String {
        let advice = count == 1
            ? paletteText("Add it as its own project to get worktrees and diffs.")
            : paletteText("Add them as separate projects to get worktrees and diffs.")
        return isPartial ? advice + " " + paletteText("There may be more than are listed.") : advice
    }

    static func add(count: Int) -> String { count == 1 ? paletteText("Add 1 Project") : paletteText("Add \(count) Projects") }

    /// Nil when nothing failed.
    static func failure(_ added: AddedProjects) -> String? {
        guard let first = added.failures.first else { return nil }
        let names = added.failures.map { "“\(($0.path as NSString).lastPathComponent)”" }
        let what = names.count > 3 ? paletteText("Couldn’t add \(names.count) projects.") : paletteText("Couldn’t add \(names.formatted(.list(type: .and))).")
        return what + " " + ErrorMessage.text(for: first.error)
    }
}
