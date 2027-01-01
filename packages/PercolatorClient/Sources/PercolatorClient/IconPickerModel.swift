import Foundation
import Observation
import PercolatorProtocol

/// The icon picker's pure state, for spaces and projects (#133, #1583): which tab opens, error wording, target scope, how
/// a found candidate is stored.
public struct IconPickerModel: Equatable, Sendable {
    /// `letter` is a space's, `image` a project's.
    public enum Tab: CaseIterable, Sendable { case letter, symbol, emoji, image }
    public var tab: Tab

    /// A space's tabs; no emoji while its daemon can't keep one.
    public static func spaceTabs(emoji: Bool) -> [Tab] { emoji ? [.letter, .symbol, .emoji] : [.letter, .symbol] }
    /// A project's tabs.
    public static func projectTabs(emoji: Bool) -> [Tab] { emoji ? [.symbol, .emoji, .image] : [.symbol, .image] }

    /// How a picked candidate becomes the icon: a flat image is stored as `{"image": path}`; an Icon Composer bundle
    /// is rendered by the daemon first (`project.importIcon(sourcePath:)`) and the returned path stored.
    public enum Route: Equatable, Sendable {
        case store(String)
        case render(String)
    }

    public static func route(for candidate: IconCandidate) -> Route {
        switch candidate.kind {
        case .iconComposer: .render(candidate.path)
        case .xcodeAppIcon, .android, .web, .file: .store(candidate.path)
        }
    }

    /// A candidate tile's label: the file (or bundle) name.
    public static func fileName(of candidate: IconCandidate) -> String { (candidate.path as NSString).lastPathComponent }

    /// A candidate tile's secondary text: where the daemon found it.
    public static func kindText(_ kind: IconCandidateKind) -> String {
        switch kind {
        case .xcodeAppIcon: String(localized: "Xcode app icon")
        case .iconComposer: String(localized: "Icon Composer")
        case .android: String(localized: "Android")
        case .web: String(localized: "Web")
        case .file: String(localized: "Image")
        }
    }

    /// The candidate is the image in effect (same repo-relative path). A rendered bundle is stored elsewhere, so it is
    /// never current.
    public static func isCurrent(_ candidate: IconCandidate, settings: ProjectSettings?) -> Bool {
        if let detected = settings?.detectedIconPath { return detected == candidate.path }
        guard case .image(let path)? = (settings ?? ProjectSettings())[.icon].effective?.iconValue else { return false }
        return path == candidate.path
    }

    /// The image in effect when the search didn't find it (chosen from a file, a rendered bundle): shown before the
    /// found ones, else what is in use would be missing.
    public static func ownImage(_ settings: ProjectSettings?, found: [IconCandidate]) -> IconCandidate? {
        guard case .image(let path, let token)? = settings?.resolvedIcon, !found.contains(where: { $0.path == path }) else { return nil }
        return IconCandidate(path: path, kind: .file, token: token)
    }

    /// The tab follows the current layered value; no value opens Symbol.
    public init(display: SettingsModel.IconDisplay) {
        switch display {
        case .image: tab = .image
        case .emoji: tab = .emoji
        case .symbol, .none: tab = .symbol
        }
    }

    /// The tab of a space's icon (a kind this version doesn't know draws the letter).
    public init(space icon: SpaceIcon) {
        switch icon {
        case .letter, .unknown: tab = .letter
        case .symbol: tab = .symbol
        case .emoji: tab = .emoji
        }
    }

    /// Inline error text for a failed choice or import; `wording` says anything but an image of the wrong size or kind.
    public static func message(for error: any Error, wording: (any Error) -> String = { $0.localizedDescription }) -> String {
        switch error as? SettingsModel.IconImportError {
        case .tooLarge?: String(localized: "That image is larger than 1 MB.")
        case .unsupportedType?: String(localized: "Use a PNG, JPEG, HEIC, PDF or SVG image.")
        case nil: wording(error)
        }
    }

    /// Where a pick goes: Shared when the row's scope is Shared, else User.
    public static func scopeAction(for scope: SettingScope) -> SettingScopeAction {
        scope.kind == .shared ? .useShared : .useUser
    }
}

/// The project editor's state, held outside its popover (the system closes it while a file panel takes focus, which
/// would drop view state): presentation, chosen tab, in-flight flag, inline error and the Image tab's search. A choice
/// applies at once and leaves the editor open (#1583).
@MainActor
@Observable
public final class IconPickerFlow {
    public enum Outcome: Equatable, Sendable { case ignored, succeeded, failed }

    /// The Image tab's search: nothing asked yet, asking, the ranked candidates, none found, or the failure's message.
    public enum SearchState: Equatable, Sendable {
        case idle
        case searching
        case results([IconCandidate])
        case empty
        case failed(String)
    }

    /// Closing the editor (any way) forgets the search, the tab and the error: it opens on what is in use.
    public var isPresented = false {
        didSet {
            guard !isPresented, oldValue else { return }
            resetSearch()
            chosenTab = nil
            errorText = nil
        }
    }
    /// The tab the person picked; nil = the one the current value opens.
    public var chosenTab: IconPickerModel.Tab?
    public private(set) var errorText: String?
    /// A choice is being sent, or waits for the one before it.
    public var isWorking: Bool { running > 0 }
    /// The custom colour the picker rests on, until it is sent and answered; nil shows the project's.
    public var customTint: String?
    public private(set) var searchState: SearchState = .idle
    /// Bumped by `resetSearch`: an answer for an older search is dropped.
    private var searchGeneration = 0
    private var running = 0
    /// The newest choice: the next one waits for it.
    @ObservationIgnored private var last: Task<Outcome, Never>?
    @ObservationIgnored private var sentTint: String?
    @ObservationIgnored private let wording: (any Error) -> String

    public init(wording: @escaping (any Error) -> String = { $0.localizedDescription }) { self.wording = wording }

    public func clearError() { errorText = nil }

    /// Asks the daemon for the project's icon candidates. Ignored while a search is running; a failure keeps its
    /// message in `searchState` (searching again retries). Never closes the editor.
    @discardableResult
    public func search(_ project: ProjectID, store: some IconPickerStore) async -> Outcome {
        guard searchState != .searching else { return .ignored }
        searchState = .searching
        errorText = nil
        let generation = searchGeneration
        do {
            let candidates = try await store.projectIconCandidates(project)
            guard generation == searchGeneration else { return .ignored }
            searchState = candidates.isEmpty ? .empty : .results(candidates)
            return .succeeded
        } catch {
            guard generation == searchGeneration else { return .ignored }
            searchState = .failed(IconPickerModel.message(for: error, wording: wording))
            return .failed
        }
    }

    /// Forgets the found images (the editor closing): reopening looks again.
    public func resetSearch() {
        searchGeneration += 1
        searchState = .idle
    }

    /// Makes `candidate` the icon in `scope` (`IconPickerModel.route`), through `run`: a failure shows
    /// inline.
    @discardableResult
    public func pick(_ candidate: IconCandidate, project: ProjectID, scope: SettingScopeAction, store: some IconPickerStore) async -> Outcome {
        await run {
            switch IconPickerModel.route(for: candidate) {
            case .store(let path):
                try await store.setIcon(.image(path), project: project, scope: scope)
            case .render(let source):
                let path = try await store.importProjectIcon(project, sourcePath: source)
                try await store.setIcon(.image(path), project: project, scope: scope)
            }
        }
    }

    /// Sends the custom colour still waiting, once; a refused one no longer shows as the project's.
    public func sendCustomTint(_ send: @escaping @MainActor (String) async throws -> Void) async -> Outcome {
        guard let hex = customTint, hex != sentTint else { return .ignored }
        sentTint = hex
        let outcome = await run { try await send(hex) }
        if sentTint == hex { sentTint = nil }
        if customTint == hex { customTint = nil }
        return outcome
    }

    /// Runs one choice after those made before it, so the last one made is the one that stays. A failure leaves its
    /// message in `errorText`.
    public func run(_ work: @escaping @MainActor () async throws -> Void) async -> Outcome {
        running += 1
        errorText = nil
        let previous = last
        // Its own task: the view that asked may be gone, or its task cancelled, before the answer.
        let task = Task { () -> Outcome in
            _ = await previous?.value
            defer { running -= 1 }
            do {
                try await work()
                return .succeeded
            } catch {
                errorText = IconPickerModel.message(for: error, wording: wording)
                return .failed
            }
        }
        last = task
        return await task.value
    }
}
