import Foundation
import PercolatorClient
import PercolatorProtocol

/// One scene's New Session drafts, one per host (#1083, iOS; the Mac's `SceneModel` keeps its own): kept while the scene
/// lives, so ✎ / ⌘N reopens one, dropped with the scene, its host, its host's store or its project. A dropped draft
/// discards what it staged (ADR 0021).
@MainActor public final class NewSessionDrafts {
    public private(set) var drafts: [HostRef: NewSessionDraft] = [:]
    private let refused = RefusedDrafts()
    /// UI-test seam (#909): every draft made from now on attaches this file in place of the picker.
    public var testAttachFile: URL?

    public init(testAttachFile: URL? = nil) {
        self.testAttachFile = testAttachFile
    }

    /// The project New Session opens on: `requested` (a project header's `+`), else a kept draft holding text or files
    /// keeps its own, else `selected` (the shown session's or project's), else the kept draft's last pick. Nil = none
    /// to go on: the project step asks. Only projects in `projects` count.
    public static func project(
        requested: ProjectID?, selected: ProjectID?, kept: ProjectID?, keptIsBlank: Bool, projects: Set<ProjectID>
    ) -> ProjectID? {
        let listed = { (id: ProjectID?) in id.flatMap { projects.contains($0) ? $0 : nil } }
        let keptOwn = keptIsBlank ? nil : kept
        return listed(requested) ?? listed(keptOwn) ?? listed(selected) ?? listed(kept)
    }

    /// The draft on `host` read from `source` for a New Session asked on `requested` with `selected` shown; nil = the
    /// project step (no project to go on). A kept draft is reused (its project moved per `project(...)`); one reading a
    /// replaced store is dropped first.
    public func draft(
        on host: HostRef, source: any NewSessionSource, requested: ProjectID?, selected: ProjectID?
    ) -> NewSessionDraft? {
        if let back = refused.take(on: host, source: source, requested: requested, over: drafts[host]) {
            drop(host)
            drafts[host] = back
        }
        let kept = current(on: host, source: source)
        // One being created is the session starting: a new draft takes its place, on the same project.
        let last = kept ?? drafts[host]
        let projects = Set(source.projects.map(\.id))
        guard let project = Self.project(
            requested: requested, selected: selected, kept: last?.projectID, keptIsBlank: kept?.isBlank ?? true, projects: projects)
        else { return nil }
        return draft(on: host, source: source, project: project)
    }

    /// The draft on `host` set to `project` (the project step's pick); made when there is none.
    public func draft(on host: HostRef, source: any NewSessionSource, project: ProjectID) -> NewSessionDraft? {
        guard source.projects.contains(where: { $0.id == project }) else { return nil }
        if let kept = current(on: host, source: source) {
            kept.setProject(project)
            return kept
        }
        let made = NewSessionDraft(host: host, project: project, source: source)
        made.testAttachFile = testAttachFile
        drafts[host] = made
        return made
    }

    /// The kept draft on `host` while it still reads `source` and its project is listed; else it goes (what it staged too).
    private func current(on host: HostRef, source: any NewSessionSource) -> NewSessionDraft? {
        guard let kept = drafts[host], !kept.isCreating else { return nil }
        if kept.reads(source), source.projects.contains(where: { $0.id == kept.projectID }) { return kept }
        drop(host)
        return nil
    }

    /// `draft`'s create was refused: it comes back when another took its place meanwhile (`RefusedDrafts`).
    public func noteRefused(_ draft: NewSessionDraft) { refused.add(draft, current: drafts[draft.host]) }

    private func drop(_ host: HostRef) {
        guard let gone = drafts.removeValue(forKey: host), !gone.isCreating else { return }
        Task { await gone.close() }
    }

    /// What a registered host offers its draft: the store it reads and, while connected, its projects (nil = not
    /// connected: the draft stays).
    public struct Live {
        public let source: any NewSessionSource
        public let projects: Set<ProjectID>?

        public init(source: any NewSessionSource, projects: Set<ProjectID>?) {
            self.source = source
            self.projects = projects
        }
    }

    /// Keeps the drafts of hosts in `live` that still read that host's store and, while connected, still have their project.
    public func prune(_ live: [HostRef: Live]) {
        let keep = { (draft: NewSessionDraft) in
            guard let entry = live[draft.host], draft.reads(entry.source) else { return false }
            return entry.projects?.contains(draft.projectID) ?? true
        }
        for (host, draft) in drafts where !keep(draft) { drop(host) }
        refused.prune(keeping: keep)
    }

    /// The scene went: every draft goes, discarding what it staged.
    public func removeAll() {
        for host in Array(drafts.keys) { drop(host) }
        refused.prune { _ in false }
    }

    public static let projectStepID = "new-session-choose-project"

    /// The project step: `host`'s projects, each opening New Session on it (`open` builds the page then).
    public static func projectStep(
        _ projects: [Project], on host: HostRef, open: @escaping @MainActor @Sendable (ProjectID) -> PalettePage?
    ) -> PalettePage {
        let items = projects.map { project in
            PaletteItem(
                id: "\(projectStepID)-\(project.id)", title: project.name, subtitle: project.path, symbol: "folder",
                section: projectStepID,
                actions: [PaletteAction(id: "choose", title: String(localized: "Choose", bundle: #bundle), effect: .pushPage {
                    open(project.id)
                })],
                projectMark: PaletteProjectMark(project, host: host))
        }
        return PalettePage(id: projectStepID, title: String(localized: "New Session", bundle: #bundle), content: .list(items))
    }
}
