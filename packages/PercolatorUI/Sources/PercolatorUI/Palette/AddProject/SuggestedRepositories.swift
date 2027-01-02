import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// Add Project's **Used with agents** (#1728): the host's repositories with Claude Code or Codex conversations that aren't
/// projects yet. Nothing is selected until the person does. The daemon reads (`host.usedRepositories`).
@MainActor @Observable
public final class SuggestedRepositories {
    /// (includesGuarded) -> `DaemonStore.usedRepositories`.
    public typealias Find = @MainActor @Sendable (Bool) async throws -> HostUsedRepositories

    /// They show in place of the folders.
    public internal(set) var isShown = false
    /// Looking into the folders macOS guards, as the person asked.
    private(set) var isLooking = false
    /// Why the last add or look failed.
    private(set) var failure: String?
    private var answer: HostUsedRepositories?
    private var selection: Set<String> = []

    /// What the host calls a provider.
    @ObservationIgnored let providerName: @MainActor (ProviderID) -> String
    @ObservationIgnored private let find: Find

    public init(providerName: @escaping @MainActor (ProviderID) -> String, find: @escaping Find) {
        self.providerName = providerName
        self.find = find
    }

    /// The one used last first.
    var repositories: [UsedRepository] { answer?.repositories ?? [] }
    /// In the order listed.
    var selected: [UsedRepository] { repositories.filter { selection.contains($0.path) } }
    /// Some were used in folders macOS guards, which nobody looked into.
    var hasUnchecked: Bool { answer?.unchecked == true }
    /// There is something to suggest; the place stays while it is the one shown.
    var isOffered: Bool { isShown || !repositories.isEmpty || hasUnchecked }
    var home: String { answer?.home ?? "" }
    var risk: FolderRisk? { selected.lazy.compactMap(\.risk).first }

    /// Asks the daemon. A failure suggests nothing and says nothing: nobody asked for this.
    func load() async {
        guard let found = try? await find(false), answer == nil else { return }
        answer = found
    }

    /// The person asked to look into the folders macOS guards too, which may prompt on the host's screen.
    func lookInGuarded() async {
        guard !isLooking else { return }
        isLooking = true
        failure = nil
        defer { isLooking = false }
        do {
            answer = try await find(true)
            if hasUnchecked { failure = SuggestedRepositoriesText.denied }
        } catch { failure = ErrorMessage.text(for: error) }
    }

    func isSelected(_ repository: UsedRepository) -> Bool { selection.contains(repository.path) }

    func select(_ repository: UsedRepository, _ isSelected: Bool) {
        failure = nil
        if isSelected { selection.insert(repository.path) } else { selection.remove(repository.path) }
    }

    /// The ones at `paths` are projects now; the ones refused stay selected.
    func added(paths: Set<String>, failure: String?) {
        answer?.repositories.removeAll { paths.contains($0.path) }
        selection.subtract(paths)
        self.failure = failure
    }
}

/// What **Used with agents** says. Pure.
enum SuggestedRepositoriesText {
    static var place: String { paletteText("Used with agents") }

    static func count(_ count: Int) -> String { count == 1 ? paletteText("1 repository") : paletteText("\(count) repositories") }

    /// Names the providers there are conversations of.
    static func title(_ repositories: [UsedRepository], name: (ProviderID) -> String) -> String {
        let names = Set(repositories.flatMap { $0.uses.map(\.provider) }).sorted().map(name)
        return names.isEmpty
            ? paletteText("Repositories used with agents") : paletteText("Repositories used with \(names.formatted(.list(type: .and)))")
    }

    /// Who, how often and when.
    static func detail(_ repository: UsedRepository, now: Date, name: (ProviderID) -> String) -> String {
        let names = repository.uses.map { name($0.provider) }.formatted(.list(type: .and))
        let count = repository.conversations == 1 ? paletteText("1 conversation") : paletteText("\(repository.conversations) conversations")
        // A host's clock can be ahead of this one.
        let formatter = RelativeDateTimeFormatter()
        formatter.dateTimeStyle = .named
        return [names, count, formatter.localizedString(for: min(repository.lastUsed, now), relativeTo: now)].joined(separator: " · ")
    }

    /// They were asked for, and macOS said no.
    static var denied: String {
        paletteText("macOS didn’t let Percolator look in some folders. Allow it in System Settings, under Privacy & Security, then try again.")
    }

    static func unchecked(hostName: String) -> String {
        paletteText("Some were used in folders macOS protects, such as Documents. Percolator hasn’t looked there. If it does, macOS may ask for permission on \(hostName).")
    }
}
