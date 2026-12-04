import Foundation
import PercolatorProtocol

/// One Archive of a session as both apps ask it (#1268, decisions on #1244): the request to send next, the question a
/// refusal asks and how the person's answer changes the request. Every refusal changes nothing on the daemon, so each
/// answer is added to the same request and it is sent again: the children choice, then the parent's own questions.
/// Cancel is simply not sending again.
public struct ArchiveFlow: Equatable, Sendable {
    /// What to send next (`DaemonStore.archiveSession(_:)`).
    public private(set) var params: SessionArchiveParams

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
        }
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
