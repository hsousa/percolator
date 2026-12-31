import Foundation
import PercolatorClient
import PercolatorProtocol

/// One window's New Session drafts on issues (#1617), one per host and issue: ⌘N's draft is never touched. One the person
/// wrote in is kept, dropped with its project, its host or the window; a dropped draft discards what it staged (ADR 0021).
@MainActor public final class WorkItemDrafts {
    private struct Key: Hashable {
        var host: HostRef
        var item: WorkItem.Identity
    }

    private var kept: [Key: NewSessionDraft] = [:]
    /// UI-test seam (#909), as `NewSessionDrafts`.
    public var testAttachFile: URL?

    public init() {}

    public var drafts: [NewSessionDraft] { Array(kept.values) }

    /// The issue's draft, its prompt filled in (`NewSessionDraft.startWorkItem`); made on `project` when there is none, its
    /// host's store was replaced or its create is in flight (that one is the session starting: left to finish). Nil when
    /// `project` isn't the source's.
    public func draft(
        for item: WorkItem, title: String?, on host: HostRef, source: any NewSessionSource, project: ProjectID
    ) -> NewSessionDraft? {
        guard source.projects.contains(where: { $0.id == project }) else { return nil }
        let key = Key(host: host, item: item.identity)
        // One being sent has an empty composer until it is refused and its message comes back.
        for (other, draft) in kept where other != key && !draft.isCreating && draft.holdsOnlyFilledPrompt { drop(other) }
        if let draft = kept[key], !draft.isCreating, draft.reads(source), draft.project != nil {
            draft.setProject(project)
            draft.startWorkItem(title: title)
            return draft
        }
        drop(key)
        let made = NewSessionDraft(host: host, project: project, workItem: item, source: source)
        made.testAttachFile = testAttachFile
        made.startWorkItem(title: title)
        kept[key] = made
        return made
    }

    /// The project of the issue's kept draft the person wrote in: Start Session goes back to it without asking again.
    public func project(of item: WorkItem, on host: HostRef, source: any NewSessionSource) -> ProjectID? {
        guard let draft = kept[Key(host: host, item: item.identity)], !draft.isCreating, draft.reads(source),
              draft.project != nil, !draft.holdsOnlyFilledPrompt else { return nil }
        return draft.projectID
    }

    /// Keeps the drafts of hosts in `live` that still read that host's store and, while connected, still have their project.
    public func prune(_ live: [HostRef: NewSessionDrafts.Live]) {
        for (key, draft) in kept {
            if let entry = live[key.host], draft.reads(entry.source), entry.projects?.contains(draft.projectID) ?? true { continue }
            drop(key)
        }
    }

    /// The hosts still known: the others' drafts go.
    public func prune(hosts: Set<HostRef>) {
        for key in kept.keys where !hosts.contains(key.host) { drop(key) }
    }

    /// `host`'s projects as they are now: the drafts of the others there go.
    public func prune(on host: HostRef, projects: Set<ProjectID>) {
        for (key, draft) in kept where key.host == host && !projects.contains(draft.projectID) { drop(key) }
    }

    public func removeAll() {
        for key in Array(kept.keys) { drop(key) }
    }

    private func drop(_ key: Key) {
        guard let gone = kept.removeValue(forKey: key), !gone.isCreating else { return }
        Task { await gone.close() }
    }
}

/// Start Session on an issue, asked in a window (#1617): its title is looked up for at most `patience`, then New Session
/// opens with or without it.
@MainActor @Observable public final class WorkItemStarter {
    public static let patience: Duration = .seconds(2)

    /// The issue whose title is being looked up (its button shows progress).
    public private(set) var pending: WorkItem?
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var task: Task<Void, Never>?
    /// GitHub's titles looked up in this window; a later look at the page asks again.
    @ObservationIgnored private var titles: [WorkItem.Identity: String] = [:]

    public init(clock: any Clock<Duration> = ContinuousClock()) {
        self.clock = clock
    }

    isolated deinit { task?.cancel() }

    /// The issue's title as a tab of `session` that shows it says it: only its own page does.
    public static func pageTitle(of item: WorkItem, in session: Session) -> String? {
        session.browserTabs?.lazy.compactMap { tab in
            item.shown(at: tab.url).flatMap { shown in tab.title.flatMap { issueTitle($0, of: shown) } }
        }.first
    }

    /// `page`'s title without the issue's key and the site's name (#1618): `[ENG-1] Crash - Jira`, `ENG-1 Crash`. Nil when
    /// it doesn't start with the key: a board's, or a page still loading. GitHub's is as is (never used, see `title`).
    private static func issueTitle(_ page: String, of item: WorkItem) -> String? {
        switch item.tracker {
        case .github: return page
        case .gitlab, .forejo: return forgeTitle(page, of: item)
        default: break
        }
        var title = page[...]
        if title.hasPrefix("[\(item.reference)]") {
            title = title.dropFirst(item.reference.count + 2)
        } else if title.hasPrefix(item.reference) {
            title = title.dropFirst(item.reference.count)
            guard let next = title.first, next == ":" || next.isWhitespace else { return nil }
            if next == ":" { title = title.dropFirst() }
        } else {
            return nil
        }
        if item.tracker == .jira, let site = title.range(of: " - ", options: .backwards) {
            title = title[..<site.lowerBound] // Named by its administrator: `ASF Jira`.
        } else if item.tracker == .linear, let site = title.firstMatch(of: /\s[-–—|]\sLinear$/) {
            title = title[..<site.range.lowerBound]
        }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// GitLab's `Crash (#1) · Issues · group / project · GitLab` and Forejo's `#1 - Crash - repo - site` (#1619), whose site
    /// is named by its administrator.
    private static func forgeTitle(_ page: String, of item: WorkItem) -> String? {
        var title = page[...]
        if item.tracker == .gitlab {
            guard let number = title.range(of: " (\(item.reference)) · ", options: .backwards) else { return nil }
            title = title[..<number.lowerBound]
        } else {
            guard title.hasPrefix("\(item.reference) - ") else { return nil }
            title = title.dropFirst(item.reference.count + 3)
            let repository = item.repository ?? ""
            let names = [repository, repository.split(separator: "/").last.map(String.init) ?? repository]
            if let rest = names.lazy.compactMap({ title.range(of: " - \($0) - ", options: [.backwards, .caseInsensitive]) }).first {
                title = title[..<rest.lowerBound]
            }
        }
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Looks up the title of an issue on screen that has no session (#1707): `start` then opens at once.
    public func prepare(_ item: WorkItem, previews: LinkPreviewCache) async {
        if let title = await Self.gitHubTitle(of: item, previews: previews) { titles[item.identity] = title }
    }

    /// Runs `open` with the title, or nil when there is none in time: at once for one known already. Asking
    /// again for the pending issue changes nothing; another issue takes its place.
    public func start(_ item: WorkItem, pageTitle: String?, previews: LinkPreviewCache, open: @escaping @MainActor (String?) -> Void) {
        if let pending, pending.isSameItem(as: item) { return }
        cancel()
        if let title = titles[item.identity] { return open(title) }
        pending = item
        let clock = clock
        task = Task { [weak self] in
            let title = await Self.title(of: item, pageTitle: pageTitle, previews: previews, clock: clock)
            guard !Task.isCancelled, let self else { return }
            pending = nil
            task = nil
            open(title)
        }
    }

    /// The window moved on (another host): nothing opens.
    public func cancel() {
        task?.cancel()
        task = nil
        pending = nil
    }

    /// GitHub's title from `gh` (the issue's card); other trackers' from the page. A web page's own title never stands in
    /// for GitHub's (`linkPreviews.generic`).
    static func title(of item: WorkItem, pageTitle: String?, previews: LinkPreviewCache, clock: any Clock<Duration>) async -> String? {
        guard item.tracker == .github else { return pageTitle }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask { await gitHubTitle(of: item, previews: previews) }
            group.addTask {
                try? await clock.sleep(for: patience)
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    private static func gitHubTitle(of item: WorkItem, previews: LinkPreviewCache) async -> String? {
        guard item.tracker == .github, let url = URL(string: item.url) else { return nil }
        guard case .preview(let preview) = await previews.outcome(for: url), [.githubIssue, .githubPullRequest].contains(preview.kind) else { return nil }
        return preview.title
    }
}
