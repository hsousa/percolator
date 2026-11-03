import Foundation
import Observation
import PercolatorProtocol

/// The Settings icon picker's pure state: which tab opens, error wording, target scope, how a found candidate is
/// stored.
public struct IconPickerModel: Equatable, Sendable {
    public enum Tab: CaseIterable, Sendable { case symbol, image, search }
    public var tab: Tab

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
        guard case .image(let path)? = (settings ?? ProjectSettings())[.icon].effective?.iconValue else { return false }
        return path == candidate.path
    }

    /// The tab follows the current layered value; no value opens Symbol.
    public init(display: SettingsModel.IconDisplay) {
        switch display {
        case .image: tab = .image
        case .symbol, .none: tab = .symbol
        }
    }

    /// Inline error text for a failed choice or import.
    public static func message(for error: any Error) -> String {
        switch error as? SettingsModel.IconImportError {
        case .tooLarge?: String(localized: "That image is larger than 1 MB.")
        case .unsupportedType?: String(localized: "Use a PNG, JPEG, HEIC, PDF or SVG image.")
        case nil: error.localizedDescription
        }
    }

    /// Where a pick goes: Shared when the row's scope is Shared, else User.
    public static func scopeAction(for scope: SettingScope) -> SettingScopeAction {
        scope.kind == .shared ? .useShared : .useUser
    }
}

/// The picker popover's state, held outside the popover (the system closes it while a file panel takes focus, which
/// would drop view state): presentation, chosen tab, in-flight flag, inline error and the Search tab's last answer.
@MainActor
@Observable
public final class IconPickerFlow {
    public enum Outcome: Equatable, Sendable { case ignored, succeeded, failed }

    /// The Search tab: nothing asked yet, asking, the ranked candidates, none found, or the failure's message.
    public enum SearchState: Equatable, Sendable {
        case idle
        case searching
        case results([IconCandidate])
        case empty
        case failed(String)
    }

    /// Closing the popover (any way) forgets the Search results.
    public var isPresented = false {
        didSet { if !isPresented, oldValue { resetSearch() } }
    }
    /// The tab the person picked; nil = the one the current value opens.
    public var chosenTab: IconPickerModel.Tab?
    public private(set) var errorText: String?
    public private(set) var isWorking = false
    public private(set) var searchState: SearchState = .idle
    /// Bumped by `resetSearch`: an answer for an older search is dropped.
    private var searchGeneration = 0

    public init() {}

    public func clearError() { errorText = nil }

    /// Asks the daemon for the project's icon candidates. Ignored while a search is running; a failure keeps its
    /// message in `searchState` (searching again retries). Never closes the popover.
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
            searchState = .failed(IconPickerModel.message(for: error))
            return .failed
        }
    }

    /// Forgets the Search tab's results (a successful choice, the popover closing): reopening starts from `.idle`.
    public func resetSearch() {
        searchGeneration += 1
        searchState = .idle
    }

    /// Makes `candidate` the icon in `scope` (`IconPickerModel.route`), through `run`: success closes the popover, a
    /// failure shows inline; ignored while another choice runs.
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

    /// Runs one choice. Success closes the popover; failure keeps (re-opens) it with the error shown. Ignored while
    /// another choice is in flight.
    public func run(_ work: @MainActor () async throws -> Void) async -> Outcome {
        guard !isWorking else { return .ignored }
        isWorking = true
        errorText = nil
        defer { isWorking = false }
        do {
            try await work()
            isPresented = false
            chosenTab = nil
            resetSearch()
            return .succeeded
        } catch {
            errorText = IconPickerModel.message(for: error)
            isPresented = true
            return .failed
        }
    }
}
