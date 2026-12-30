import Foundation
import PercolatorProtocol

/// What a `browser.*` request names (#319): its session, or a tab whose owning session the store resolves.
enum BrowserTarget: Equatable, Sendable {
    case session(SessionID)
    case tab(BrowserTabID)
}

extension Request {
    /// Non-nil for every `browser.*` request (`ToolScopeRoutingTests.everyBrowserRequestNamesItsTarget`), nil otherwise.
    var browserTarget: BrowserTarget? {
        switch self {
        case .browserOpen(let params): .session(params.sessionID)
        case .browserSetAppearance(let params): .tab(params.tabID)
        case .browserSetKeepAwake(let params): .tab(params.tabID)
        case .browserSleepPicture(let target): .tab(target.tabID)
        case .browserFind(let params): .tab(params.tabID)
        case .browserSetHeld(let params): .tab(params.tabID)
        case .browserNavigate(let params): .tab(params.tabID)
        case .browserBack(let target), .browserForward(let target), .browserReload(let target), .browserControl(let target):
            .tab(target.tabID)
        case .browserViewerAttach(let params): .tab(params.tabID)
        case .browserNativeAnswer(let params): .tab(params.tabID)
        case .browserGeometry(let params): .tab(params.tabID)
        case .browserInput(let params): .tab(params.tabID)
        case .browserZoom(let params): .tab(params.tabID)
        case .browserMediaAttach(let params): .tab(params.tabID)
        case .browserMediaDetach(let params): .tab(params.tabID)
        case .browserCdp(let params): .tab(params.tabID)
        case .browserInspectorOpen(let target), .browserInspectorClose(let target): .tab(target.tabID)
        case .browserNotesLookup(let params): .tab(params.tabID)
        case .browserNotesList(let params): .tab(params.tabID)
        case .browserNotesAdd(let params): .tab(params.tabID)
        case .browserNotesEdit(let params): .tab(params.tabID)
        case .browserNotesRemove(let params): .tab(params.tabID)
        case .browserNotesClear(let params): .tab(params.tabID)
        case .browserNotesSetAgent(let params): .tab(params.tabID)
        case .browserNotesSend(let params): .tab(params.tabID)
        default: nil
        }
    }

    /// `browser.inspector.open|close` (#416): the person's, never a tool connection's.
    var isBrowserInspector: Bool {
        switch self {
        case .browserInspectorOpen, .browserInspectorClose: true
        default: false
        }
    }

    /// `browser.notes.*` (#1644, ADR 0069): the person's, never a tool connection's.
    var isBrowserNotes: Bool {
        switch self {
        case .browserNotesLookup, .browserNotesList, .browserNotesAdd, .browserNotesEdit, .browserNotesRemove, .browserNotesClear,
             .browserNotesSetAgent, .browserNotesSend: true
        default: false
        }
    }

    /// `browser.setKeepAwake|sleepPicture` (#1666): the person's, never a tool connection's.
    var isBrowserSleep: Bool {
        switch self {
        case .browserSetKeepAwake, .browserSleepPicture: true
        default: false
        }
    }

    /// Refused to an unverified local caller (ADR 0007, #520): the inspector (DevTools on the person's signed-in tabs) and
    /// anything aimed at its surface (input, video, viewing), answers to a page's prompts (permissions, file choosers),
    /// `browser.control` (the person taking a tab over from the agent), holding a tab (#1680), finding in a page, notes on a page (#1644) and what a tab's sleep holds (#1666).
    var isBrowserPersonsAlone: Bool {
        if isBrowserNotes || isBrowserSleep { return true }
        return switch self {
        case .browserInspectorOpen, .browserInspectorClose, .browserNativeAnswer, .browserControl, .browserFind, .browserSetHeld: true
        case .browserInput(let params): params.surface == .inspector
        case .browserMediaAttach(let params): params.surface == .inspector
        case .browserViewerAttach(let params): params.surface == .inspector
        default: false
        }
    }

    /// `browser.viewer.attach` / `browser.native.answer` (#344): local, non-tool connections only.
    var isBrowserNativeUI: Bool {
        switch self {
        case .browserViewerAttach, .browserNativeAnswer: true
        default: false
        }
    }
}

extension DaemonServer {
    /// Why a `browser.*` request is refused before it runs, or nil. Fails closed: one naming no target is
    /// `invalidRequest` for every connection. A remote connection needs the topic of the session it names, or of the
    /// session holding its tab (unknown tab `notFound`; no resolver `invalidRequest`). Native UI requests (#344) are
    /// `invalidRequest` for a remote connection whatever its topics, and so is a `browser.input` with `args` or without
    /// `remote` (#317).
    static func browserRefusal(
        _ request: Request, sessions: (any SessionResolving)?, kind: ConnectionKind, topics: Set<SessionID>
    ) async -> ProtocolError? {
        guard let target = request.browserTarget else {
            return ProtocolError(code: .invalidRequest, message: "browser request without a session or tab")
        }
        guard kind.isRemote else { return nil }
        if request.isBrowserNativeUI { return RequestHandler.localViewersOnly(request) }
        guard let sessions else {
            return ProtocolError(code: .invalidRequest, message: "Browser requests need a session topic (session:<id>), which this daemon can't resolve")
        }
        let owner: SessionID
        switch target {
        case .session(let id):
            owner = id
        case .tab(let tab):
            guard let found = await sessions.sessionID(forBrowserTab: tab) else {
                return ProtocolError(code: .notFound, message: "No such browser tab \(tab)")
            }
            owner = found
        }
        guard topics.contains(owner) else { return notSubscribed(owner) }
        // #317: a remote viewer's input is fractional (`remote`), never the host's raw `input` args (checked after the
        // topic: an unknown or foreign tab answers as for every other request).
        if case .browserInput(let params) = request, !params.args.isEmpty || params.remote == nil {
            return ProtocolError(code: .invalidRequest, message: "Remote viewers send remote input (browser.input remote), not args")
        }
        return nil
    }
}
