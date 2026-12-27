import CoreGraphics
import Foundation
import PercolatorProtocol

/// Why a card starts as a compact row (#1152), strongest first.
public enum DiffCollapseReason: Equatable, Sendable {
    /// Over the daemon's per-file budget: no hunks at all.
    case tooLarge
    /// A binary that isn't an image: a compact row with its size change (#1153). Images get a before/after card.
    case binary
    case deleted
    case lockFile
    case generated
    case large(lines: Int)

    /// Whether the card has hunks a Show Diff could reveal.
    public var offersShowDiff: Bool {
        switch self {
        case .tooLarge, .binary: false
        default: true
        }
    }

    /// The reason chip.
    public var label: String {
        switch self {
        case .tooLarge: String(localized: "Too large to diff", bundle: #bundle)
        case .binary: String(localized: "Binary", bundle: #bundle)
        case .deleted: String(localized: "Deleted", bundle: #bundle)
        case .lockFile: String(localized: "Lock file", bundle: #bundle)
        case .generated: String(localized: "Generated", bundle: #bundle)
        case .large(let lines): String(localized: "Large: \(lines) lines", bundle: #bundle)
        }
    }
}

/// Which cards start collapsed (#1152). Pure.
public enum DiffCollapseRule {
    /// More changed lines than this collapse a card.
    public static let largeLines = 400

    static let lockFiles: Set<String> = [
        "package.resolved", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "cargo.lock",
        "gemfile.lock", "podfile.lock", "poetry.lock", "pipfile.lock", "uv.lock", "composer.lock", "go.sum", "flake.lock",
        "mix.lock", "pubspec.lock", "cartfile.resolved",
    ]
    static let generatedExtensions: Set<String> = ["pbxproj", "xcscheme", "storyboardc", "nib"]
    static let generatedSuffixes = [".min.js", ".min.css", ".map", ".snap"]

    public static func reason(for file: DiffFileSummary) -> DiffCollapseReason? {
        if file.tooLarge { return .tooLarge }
        if file.isBinary && !DiffBlobPresentation.isImage(path: file.path) { return .binary }
        if file.status == .deleted { return .deleted }
        let name = DiffPresentation.name(of: file.path).lowercased()
        if lockFiles.contains(name) { return .lockFile }
        if generatedExtensions.contains((name as NSString).pathExtension) || generatedSuffixes.contains(where: name.hasSuffix) {
            return .generated
        }
        let lines = file.additions + file.deletions
        return lines > largeLines ? .large(lines: lines) : nil
    }
}

/// A changed file at one content hash: review marks hold only while the file stays as it was.
public struct DiffFileKey: Hashable, Sendable {
    public let path: String
    public let hash: String

    public init(_ file: DiffFileSummary) {
        path = file.path
        hash = file.hash
    }
}

/// One window's review of one session's diff (#1152): the scope shown (#1154), navigator shown, Wrap Lines, folded
/// folders, cards collapsed or expanded by hand and Viewed marks (both per scope, keyed by path and hash, so an edit
/// resets them), and a file to scroll to. Lives in the window's scene model, never on the daemon. Pure.
public struct DiffReviewState: Equatable, Sendable {
    public enum NavigatorMode: Equatable, Sendable {
        case hidden
        /// Beside the cards: the tab is wide enough.
        case beside
        /// Over the cards, closing on a pick: shown by hand in a narrow tab.
        case overlay
    }

    /// The tab width from which the navigator shows on its own and sits beside the cards.
    public static let navigatorWidthThreshold: CGFloat = 900

    /// Set by the toggle (sticks for the window); nil follows the width.
    public var navigatorShown: Bool?
    public var wrapLines: Bool
    /// Navigator folders folded, by path.
    public var collapsedFolders: Set<String> = []
    /// A file to bring into view (Open in Diff, a navigator pick, ⌥↓); the surface clears it once scrolled.
    public var scrollTarget: String?
    /// What the tab shows (#1154); the marks below are the shown scope's.
    public var scope: DiffScopeChoice
    /// False for a project's workspace (ADR 0067), which has no start to compare with: the menu leaves Session out.
    public let offersSession: Bool
    /// Where the tab starts and falls back to.
    public var wholeScope: DiffScopeChoice { offersSession ? .session : .uncommitted }
    private var marks: [DiffScopeChoice: Marks] = [:]

    /// One scope's hand-set cards and Viewed marks.
    private struct Marks: Equatable, Sendable {
        /// true: expanded by hand; false: collapsed by hand.
        var handSet: [DiffFileKey: Bool] = [:]
        var viewed: Set<DiffFileKey> = []
    }

    private var handSet: [DiffFileKey: Bool] {
        get { marks[scope]?.handSet ?? [:] }
        set { marks[scope, default: Marks()].handSet = newValue }
    }

    private var viewed: Set<DiffFileKey> {
        get { marks[scope]?.viewed ?? [] }
        set { marks[scope, default: Marks()].viewed = newValue }
    }

    public init(wrapLines: Bool = false, offersSession: Bool = true) {
        self.wrapLines = wrapLines
        self.offersSession = offersSession
        scope = offersSession ? .session : .uncommitted
    }

    // MARK: Cards

    public func canExpand(_ file: DiffFileSummary) -> Bool {
        DiffCollapseRule.reason(for: file)?.offersShowDiff ?? true
    }

    /// Hand-set first, then Viewed, then the rule; a card without hunks never expands.
    public func isCollapsed(_ file: DiffFileSummary) -> Bool {
        guard canExpand(file) else { return true }
        if let expanded = handSet[DiffFileKey(file)] { return !expanded }
        return isViewed(file) || DiffCollapseRule.reason(for: file) != nil
    }

    public mutating func toggleCollapsed(_ file: DiffFileSummary) {
        setCollapsed(file, !isCollapsed(file))
    }

    public mutating func setCollapsed(_ file: DiffFileSummary, _ collapsed: Bool) {
        handSet[DiffFileKey(file)] = !collapsed
    }

    /// ⌥-click on a chevron.
    public mutating func setAllCollapsed(_ collapsed: Bool, files: [DiffFileSummary]) {
        for file in files { setCollapsed(file, collapsed) }
    }

    // MARK: Viewed

    public func isViewed(_ file: DiffFileSummary) -> Bool {
        viewed.contains(DiffFileKey(file))
    }

    /// Ticking collapses the card; unticking hands it back to its rule.
    public mutating func setViewed(_ file: DiffFileSummary, _ isViewed: Bool) {
        let key = DiffFileKey(file)
        handSet[key] = nil
        if isViewed { viewed.insert(key) } else { viewed.remove(key) }
    }

    public func viewedCount(in files: [DiffFileSummary]) -> Int {
        files.count(where: isViewed)
    }

    /// The first file not viewed after `current` in `order`, wrapping around; nil when every file is viewed.
    public func nextNotViewed(after current: String?, order: [String], files: [DiffFileSummary]) -> String? {
        let byPath = Dictionary(files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let start = current.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        for step in 0 ..< order.count {
            let path = order[(start + step) % order.count]
            if let file = byPath[path], !isViewed(file) { return path }
        }
        return nil
    }

    /// Drops the shown scope's marks of files that changed or left its diff.
    public mutating func prune(keeping files: [DiffFileSummary]) {
        guard marks[scope] != nil else { return }
        let live = Set(files.map(DiffFileKey.init))
        handSet = handSet.filter { live.contains($0.key) }
        viewed = viewed.intersection(live)
    }

    /// Open in Diff (Files tab, transcript): brings `path` into view on the Session scope (`wholeScope`), the one whose files the Files
    /// marks and the transcript's edits are (#1154: another scope may not list it, and the target would be dropped).
    public mutating func openInDiff(_ path: String) {
        scope = wholeScope
        scrollTarget = path
    }

    /// The session's commits changed (#1154): marks of commits no longer listed go, and a chosen one that left the list
    /// hands the tab back to `wholeScope`.
    public mutating func keepCommits(_ commits: [DiffCommit]) {
        let listed = Set(commits.map(\.sha))
        marks = marks.filter { key, _ in
            if case .commit(let sha) = key { listed.contains(sha) } else { true }
        }
        if case .commit(let sha) = scope, !listed.contains(sha) { scope = wholeScope }
    }

    /// ⌥↓ / ⌥↑: the file `offset` away in `order`, nil past either end. From no (or an unknown) file: the first.
    public static func neighbor(of current: String?, in order: [String], offset: Int) -> String? {
        guard let current, let index = order.firstIndex(of: current) else { return order.first }
        let next = index + offset
        return order.indices.contains(next) ? order[next] : nil
    }

    // MARK: Navigator

    public func navigatorMode(width: CGFloat) -> NavigatorMode {
        let wide = width >= Self.navigatorWidthThreshold
        guard navigatorShown ?? wide else { return .hidden }
        return wide ? .beside : .overlay
    }

    public mutating func toggleNavigator(width: CGFloat) {
        navigatorShown = navigatorMode(width: width) == .hidden
    }

    /// A pick in the overlay closes it and leaves the navigator to the width rule again.
    public mutating func didPickInNavigator(width: CGFloat) {
        if navigatorMode(width: width) == .overlay { navigatorShown = nil }
    }
}

/// Which card is on screen (#1152): the one under the top edge of the visible cards. Pure.
public enum DiffScrollSpy {
    public struct Card: Equatable, Sendable {
        public let path: String
        public let minY: CGFloat
        public let maxY: CGFloat

        public init(path: String, minY: CGFloat, maxY: CGFloat) {
            self.path = path
            self.minY = minY
            self.maxY = maxY
        }
    }

    /// `top`: the visible top in the cards' coordinates. A card whose last point is at the edge has left.
    public static func current(_ cards: [Card], top: CGFloat) -> String? {
        let ordered = cards.sorted { $0.minY < $1.minY }
        return (ordered.first { $0.maxY > top + 1 } ?? ordered.last)?.path
    }
}

public extension DiffPresentation {
    struct Totals: Equatable, Sendable {
        public let additions: Int
        public let deletions: Int

        public init(additions: Int, deletions: Int) {
            self.additions = additions
            self.deletions = deletions
        }
    }

    /// The bar's `+A −D`: text lines only.
    static func totals(_ files: [DiffFileSummary]) -> Totals {
        let text = files.filter { !$0.isBinary }
        return Totals(additions: text.reduce(0) { $0 + $1.additions }, deletions: text.reduce(0) { $0 + $1.deletions })
    }

    static func fileCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 file", bundle: #bundle) : String(localized: "\(count) files", bundle: #bundle)
    }

    static func viewedProgress(viewed: Int, total: Int) -> String {
        String(localized: "\(viewed) of \(total) viewed", bundle: #bundle)
    }

    /// The folder a card header shows (truncated from its head); nil at the root.
    static func folder(of path: String) -> String? {
        let folder = (path as NSString).deletingLastPathComponent
        return folder.isEmpty ? nil : folder
    }

    static func name(of path: String) -> String {
        (path as NSString).lastPathComponent
    }
}
