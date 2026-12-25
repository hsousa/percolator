import Foundation
import PercolatorProtocol

/// One Archive of a session as both apps ask it (#1268, decisions on #1244): the request to send next, the question a
/// refusal asks and how the person's answer changes the request. Every refusal changes nothing on the daemon, so each
/// answer is added to the same request and it is sent again: the children choice, then the parent's own questions.
/// Cancel is simply not sending again.
public struct ArchiveFlow: Equatable, Sendable {
    /// What to send next (`DaemonStore.archiveSession(_:)`).
    public private(set) var params: SessionArchiveParams
    /// The children whose queued work the person agreed to lose: `removeFromQueue` covers them all on the daemon.
    public private(set) var childrenTakenOut: Set<SessionID> = []

    /// The first request: `ifIdle` (#836, archive unasked; running work asks) and no `children` (unfinished children ask).
    /// Never asks for a worktree's removal (#749).
    public init(sessionID: SessionID) {
        params = SessionArchiveParams(sessionID: sessionID, removeWorktree: false, force: false, ifIdle: true)
    }

    /// What a refusal asks the person.
    public enum Question: Equatable, Sendable {
        /// `hasChildren`: Keep Running / Archive Them / Cancel.
        case children(ChildArchivePrompt)
        /// `childrenWouldLoseWork`: the destructive confirmation naming each child's losses.
        case childLosses(ChildArchivePrompt)
        /// `workRunning`: the parent still runs something; answered `stopWork`.
        case runningWork
        /// `workspaceDirty` or `branchUnmerged`: the parent's own losses (worded by the apps' archive refusal); answered `force`.
        case parentLosses(ProtocolError.Code)
    }

    /// The person's answer to a question (Cancel sends nothing).
    public enum Answer: Equatable, Sendable {
        /// The children stop being the parent's and keep running.
        case keepChildren
        /// The children are archived with it, their work stopped.
        case archiveChildren
        /// After `childLosses`: archive them anyway, discarding their changes and deleting their unmerged branches.
        case discardChildrenWork
        /// After `runningWork`.
        case stopWork
        /// After `parentLosses`.
        case force
        /// After a `QueuedArchivePrompt`: the work leaves the merge queue first. `children`: the ones it named.
        case removeFromQueue(children: [SessionID])
    }

    /// What `sessionQueued` asks (#1592, ADR 0061), apart from `question`: one choice isn't an answer to the request. Nil for
    /// another error, or when nothing is left to offer (show it as an error). `landing`: the session's place in the queue now.
    /// `queuedChildren`: `DaemonStore.queuedChildren(of:)`.
    public func queuedPrompt(
        for error: any Error, sessionName: String, landing: SessionLanding?, queuedChildren: [ArchiveChild] = []
    ) -> QueuedArchivePrompt? {
        guard let error = error as? ProtocolError, error.code == .sessionQueued else { return nil }
        let unnamed = unnamedChildren(queuedChildren)
        guard unnamed.isEmpty else { return QueuedArchivePrompt(sessionName: sessionName, children: unnamed) }
        // Refused even with the removal: a push has started.
        let removes = params.removeFromQueue != true && landing?.canRemove != false
        let children = error.children ?? []
        guard removes || (children.isEmpty && landing != nil) else { return nil }
        return QueuedArchivePrompt(sessionName: sessionName, children: children, offersRemoval: removes)
    }

    /// What to send while `queuedChildren` have work in the queue. The daemon's removal covers the archived children too,
    /// without a refusal: with one the person wasn't told about, it goes without, so that the refusal asks (`queuedPrompt`).
    public func request(queuedChildren: [ArchiveChild]) -> SessionArchiveParams {
        var params = params
        if !unnamedChildren(queuedChildren).isEmpty { params.removeFromQueue = nil }
        return params
    }

    private func unnamedChildren(_ queued: [ArchiveChild]) -> [ArchiveChild] {
        guard params.removeFromQueue == true, params.children == .archive else { return [] }
        return queued.filter { !childrenTakenOut.contains($0.sessionID) }
    }

    /// The question `error` asks about the session named `sessionName`; nil when it is no question (show it as an error).
    public static func question(for error: any Error, sessionName: String) -> Question? {
        guard let error = error as? ProtocolError else { return nil }
        switch error.code {
        case .hasChildren: return .children(ChildArchivePrompt(.unfinishedChildren, parentName: sessionName, children: error.children ?? []))
        case .childrenWouldLoseWork:
            return .childLosses(ChildArchivePrompt(.childrenWouldLoseWork, parentName: sessionName, children: error.children ?? []))
        case .workRunning: return .runningWork
        case .workspaceDirty, .branchUnmerged: return .parentLosses(error.code)
        default: return nil
        }
    }

    /// Adds `answer` to the request; the earlier answers stay.
    public mutating func apply(_ answer: Answer) {
        switch answer {
        case .keepChildren:
            params.children = .keep
            params.forceChildren = nil
        case .archiveChildren: params.children = .archive
        case .discardChildrenWork:
            params.children = .archive
            params.forceChildren = true
        case .stopWork:
            params.ifIdle = nil
            params.stopWork = true
        case .force:
            params.ifIdle = nil
            params.force = true
        case .removeFromQueue(let children):
            params.removeFromQueue = true
            childrenTakenOut.formUnion(children)
        }
    }
}

/// The question about archiving a session with work in the merge queue (#1592), the same wording on Mac and iOS.
public struct QueuedArchivePrompt: Equatable, Sendable {
    public enum Choice: Equatable, Sendable {
        /// `DaemonStore.setArchiveWhenLanded`; the archive request is dropped.
        case whenLanded
        /// `ArchiveFlow.Answer.removeFromQueue`, sent again.
        case removeAndArchive
        case cancel
    }

    public struct Button: Equatable, Sendable {
        public let label: String
        public let role: ChildArchivePrompt.Button.Role
        public let choice: Choice
    }

    public let sessionName: String
    /// The child sessions the queue holds, when it isn't the session itself.
    public let children: [ArchiveChild]
    /// False once its push started.
    public let offersRemoval: Bool

    public init(sessionName: String, children: [ArchiveChild] = [], offersRemoval: Bool = true) {
        self.sessionName = sessionName
        self.children = children
        self.offersRemoval = offersRemoval
    }

    public var title: String {
        switch children.count {
        case 0: String(localized: "“\(sessionName)” is in the merge queue")
        case 1: String(localized: "A child session of “\(sessionName)” is in the merge queue")
        default: String(localized: "Child sessions of “\(sessionName)” are in the merge queue")
        }
    }

    public var message: String {
        guard children.isEmpty else {
            return String(localized: "Archiving takes their work out of the queue, so it won't land.") + "\n\n" + children.map(\.name).joined(separator: "\n")
        }
        return offersRemoval
            ? String(localized: "It can be archived once its work lands. If something fails, it stays open.")
            : String(localized: "Its work is being pushed. It can be archived once that landed. If something fails, it stays open.")
    }

    public var buttons: [Button] {
        var buttons: [Button] = []
        // The parent has nothing in the queue: only its children's work could land.
        if children.isEmpty { buttons.append(Button(label: String(localized: "Archive When Landed"), role: .plain, choice: .whenLanded)) }
        if offersRemoval {
            buttons.append(Button(label: String(localized: "Remove from Queue and Archive"), role: .destructive, choice: .removeAndArchive))
        }
        return buttons + [Button(label: String(localized: "Cancel"), role: .cancel, choice: .cancel)]
    }
}

/// The alert asking about a parent's children (#1268), the same wording on Mac and iOS.
public struct ChildArchivePrompt: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// The first question: unfinished children, Keep Running / Archive Them / Cancel.
        case unfinishedChildren
        /// The second, destructive one: what archiving the children would lose.
        case childrenWouldLoseWork
    }

    /// One of the alert's buttons, in order; `answer` nil = Cancel.
    public struct Button: Equatable, Sendable {
        public enum Role: Equatable, Sendable { case plain, destructive, cancel }
        public let label: String
        public let role: Role
        public let answer: ArchiveFlow.Answer?
    }

    public let kind: Kind
    public let parentName: String
    /// The refusal's children; the alert lists `childLines`.
    public let children: [ArchiveChild]

    public init(_ kind: Kind, parentName: String, children: [ArchiveChild]) {
        self.kind = kind
        self.parentName = parentName
        self.children = children
    }

    public var title: String {
        switch kind {
        case .unfinishedChildren where children.count == 1: String(localized: "“\(parentName)” has a child session that hasn't finished")
        case .unfinishedChildren: String(localized: "“\(parentName)” has child sessions that haven't finished")
        case .childrenWouldLoseWork: String(localized: "Archiving the child sessions would lose work")
        }
    }

    /// The alert's message: what each choice does, then one line per child.
    public var message: String {
        let lead = switch kind {
        case .unfinishedChildren:
            String(localized: "Keep them running on their own, or archive them with “\(parentName)”, which stops their work.")
        case .childrenWouldLoseWork:
            String(localized: "Archiving them discards their uncommitted changes and deletes branches that aren't merged. This can't be undone.")
        }
        return childLines.isEmpty ? lead : lead + "\n\n" + childLines.joined(separator: "\n")
    }

    /// One line per child: its name, then (losses) what archiving it would lose.
    public var childLines: [String] {
        children.map { child in
            let losses = child.losses.map(Self.text(for:))
            return losses.isEmpty ? child.name : String(localized: "\(child.name): \(losses.joined(separator: ", "))")
        }
    }

    public var buttons: [Button] {
        let cancel = Button(label: String(localized: "Cancel"), role: .cancel, answer: nil)
        switch kind {
        case .unfinishedChildren:
            return [
                Button(label: String(localized: "Keep Running"), role: .plain, answer: .keepChildren),
                Button(label: String(localized: "Archive Them"), role: .destructive, answer: .archiveChildren),
                cancel,
            ]
        case .childrenWouldLoseWork:
            return [Button(label: String(localized: "Discard and Archive"), role: .destructive, answer: .discardChildrenWork), cancel]
        }
    }

    static func text(for loss: ArchiveChildLoss) -> String {
        switch loss {
        case .unmergedBranch: String(localized: "commits that aren't merged")
        case .uncommitted: String(localized: "uncommitted changes")
        case .working: String(localized: "work in progress")
        }
    }
}
