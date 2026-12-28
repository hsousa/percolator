import Foundation
import PercolatorProtocol

/// The person's DevTools inspector of a tab (#416, ADR 0003): a host surface `<tab>#inspector`, never a `BrowserTab` and
/// never addressable by tool ops. Open/close are person requests (no takeover, the agent keeps driving the page); the open
/// one is live state (`BrowserTab.inspector`, never saved). It ends with its host tab, a page crash, the host (`ready`,
/// `host.lost`) or the host's own `inspector.closed`, and is never reopened by the daemon. Host ops go only to the running
/// host (`sendToRunningHost`): a crashed host is never relaunched for an inspector.
extension BrowserService {
    struct InspectorState: Sendable {
        /// Never repeats (`nextInspectorEpoch`): an open whose state was cleared (and maybe opened again) meanwhile finds
        /// another epoch.
        var epoch: Int
        /// The host launch it was opened on; `ready` of a later one clears it.
        var launch: Int
        /// The open in flight; nil once the host answered (published).
        var opening: Task<Void, any Error>?
        var contextID: UInt32?

        var isOpen: Bool { opening == nil }
    }

    static func noInspector(_ id: BrowserTabID) -> ProtocolError {
        ProtocolError(code: .invalidRequest, message: "No inspector is open on browser tab \(id)")
    }

    // MARK: Requests

    /// Opens the tab's inspector; an open (or opening) one is answered as is. Needs the tab's host tab and the running host.
    func openInspector(_ target: BrowserTabTarget) async throws {
        let id = target.tabID
        guard !stopped, let client else { throw Self.unavailable }
        _ = try await liveTab(id)
        var launch: Int?
        // Every check again after each await (a close, another open, a destroy may run meanwhile); registers with none
        // between the last check and `inspectors[id] = …`.
        while true {
            guard !stopped else { throw Self.unavailable }
            // A close still going out first: the host must see it before this open (writes are unordered across requests).
            if let close = inspectorCloses[id]?.task {
                inspectorReopenWaiters += 1
                await close.value
                inspectorReopenWaiters -= 1
                launch = nil // the host may have changed meanwhile
                continue
            }
            if let state = inspectors[id] {
                if let opening = state.opening { try await opening.value }
                return
            }
            guard hostTabs[id] != nil else {
                throw ProtocolError(code: .invalidRequest, message: "This browser tab isn't loaded yet; navigate or reload it first")
            }
            guard let current = launch else {
                launch = await client.launchCount
                continue
            }
            nextInspectorEpoch += 1
            let epoch = nextInspectorEpoch
            let task = Task { try await self.sendInspectorOpen(id, epoch: epoch, launch: current, client: client) }
            inspectors[id] = InspectorState(epoch: epoch, launch: current, opening: task)
            try await task.value
            return
        }
    }

    private func sendInspectorOpen(_ id: BrowserTabID, epoch: Int, launch: Int, client: BrowserHostClient) async throws {
        let request = BrowserHostRequest(op: BrowserHostOp.inspectorOpen, tab: id.local)
        do {
            guard try await client.sendToRunningHost(request, launch: launch) != nil else {
                throw ProtocolError(code: .browserUnavailable, message: "The browser is restarting; try again")
            }
        } catch {
            if inspectors[id]?.epoch == epoch { inspectors[id] = nil }
            throw hostFailure(error)
        }
        // Cleared meanwhile (page crash, host lost, tab gone): the host ends its surface itself, nothing is published.
        guard !stopped, inspectors[id]?.epoch == epoch else {
            throw ProtocolError(code: .invalidRequest, message: "The inspector closed while it opened")
        }
        inspectors[id]?.opening = nil
        await publishInspector(id)
        // Viewers still attached from before are placed on the new surface.
        if surfaceViewers[id] != nil { syncSurfaceViewer(id) }
    }

    /// Closes the tab's inspector (none: nothing to do). Cleared at once; the host op follows (an open waits for it).
    func closeInspector(_ target: BrowserTabTarget) async throws {
        let id = target.tabID
        guard !stopped, let client else { throw Self.unavailable }
        _ = try await liveTab(id)
        if let opening = inspectors[id]?.opening { _ = try? await opening.value }
        guard let state = inspectors[id] else { return }
        let previous = inspectorCloses[id]?.task
        nextInspectorClose += 1
        let token = nextInspectorClose
        // The close goes after any earlier close; failures mean the host (and its surface) is gone already.
        let task = Task {
            await previous?.value
            _ = try? await client.sendToRunningHost(BrowserHostRequest(op: BrowserHostOp.inspectorClose, tab: id.local), launch: state.launch)
            self.inspectorCloseSent(id, token: token)
        }
        inspectorCloses[id] = (token, task)
        await clearInspector(id)
    }

    /// Only the newest close's entry goes (a later close replaced it and waits on this one).
    private func inspectorCloseSent(_ id: BrowserTabID, token: Int) {
        if inspectorCloses[id]?.token == token { inspectorCloses[id] = nil }
    }

    // MARK: Surface requests

    /// A surface request's host op, to the surface of the tab's open inspector on the host that opened it.
    func performSurface(_ id: BrowserTabID, _ request: (String) -> BrowserHostRequest) async throws -> BrowserHostReply {
        guard !stopped, let client else { throw Self.unavailable }
        _ = try await liveTab(id)
        guard let state = inspectors[id], state.isOpen else { throw Self.noInspector(id) }
        let reply: BrowserHostReply?
        do {
            reply = try await client.sendToRunningHost(request(BrowserHostSurface.inspector(of: id.local)), launch: state.launch)
        } catch let error as BrowserHostError where error.isUnknownTab {
            // The host's surface is gone without its `inspector.closed` reaching us: so is the inspector.
            if inspectors[id]?.epoch == state.epoch { await clearInspector(id) }
            throw Self.noInspector(id)
        } catch {
            throw hostFailure(error)
        }
        // Its host isn't running (crashed, relaunching): `host.lost` ends the inspector.
        guard let reply else { throw ProtocolError(code: .browserUnavailable, message: "The browser is restarting") }
        return reply
    }

    /// A local connection shows (or stops showing) the tab's inspector surface: placement only (no native UI on it).
    func attachSurfaceViewer(_ id: BrowserTabID, connection: UUID, attached: Bool) async throws {
        guard !stopped, client != nil else { throw Self.unavailable }
        if attached {
            _ = try await liveTab(id)
            guard inspectors[id]?.isOpen == true else { throw Self.noInspector(id) }
        }
        setSurfaceViewing(id, connection: connection, attached: attached)
    }

    func setSurfaceViewing(_ id: BrowserTabID, connection: UUID, attached: Bool) {
        let before = surfaceViewers[id] != nil
        if attached {
            surfaceViewers[id, default: []].insert(connection)
        } else {
            surfaceViewers[id]?.remove(connection)
            if surfaceViewers[id]?.isEmpty == true { surfaceViewers[id] = nil }
        }
        guard before != (surfaceViewers[id] != nil) else { return }
        touch(id)
        syncSurfaceViewer(id)
    }

    /// Serial per tab, each sending the state current at its turn (like the page's `syncViewer`).
    private func syncSurfaceViewer(_ id: BrowserTabID) {
        let previous = surfaceViewerSync[id]
        let task = Task {
            await previous?.value
            if !self.stopped, self.inspectors[id]?.isOpen == true {
                let on = self.surfaceViewers[id] != nil
                _ = try? await self.performSurface(id) { .viewer(tab: $0, attached: on) }
            }
        }
        surfaceViewerSync[id] = task
    }

    /// Test seam: waits for the surface viewer sends queued so far.
    func surfaceViewerSynced(_ id: BrowserTabID) async { await surfaceViewerSync[id]?.value }
    /// Test seam: connections showing the tab's inspector.
    func surfaceViewerCount(_ id: BrowserTabID) -> Int { surfaceViewers[id]?.count ?? 0 }
    /// Test seam: tabs with an inspector (open or opening).
    var inspectorCount: Int { inspectors.count }
    /// Test seam: the context id the service holds for the tab's inspector.
    func inspectorContext(_ id: BrowserTabID) -> UInt32? { inspectors[id]?.contextID }

    // MARK: State

    /// Publishes the inspector as the service holds it (an opening one is not yet published).
    func publishInspector(_ id: BrowserTabID) async {
        let value = inspectors[id].flatMap { $0.isOpen ? BrowserInspector(contextID: $0.contextID) : nil }
        await store.setBrowserLive(id) { $0.inspector = value }
    }

    /// Ends the tab's inspector daemon-side: state, its video streams (#418, `tabGone`) and live field. Its viewers stay
    /// (placed again on the next one). A newer inspector published while this ran keeps the live field.
    func clearInspector(_ id: BrowserTabID) async {
        guard let state = inspectors.removeValue(forKey: id) else { return }
        await media?.inspectorClosed(id, epoch: state.epoch)
        guard inspectors[id]?.isOpen != true else { return }
        await store.setBrowserLive(id) { $0.inspector = nil }
    }

    /// `BrowserMediaHost.inspectorGone`: the host has no surface for that inspector (its video ended `unknownTab`).
    func inspectorSurfaceGone(_ id: BrowserTabID, epoch: Int) async {
        if inspectors[id]?.epoch == epoch { await clearInspector(id) }
    }

    /// Synchronous part of a host tab's end (`forget`; its live state is cleared there as a whole).
    func dropInspector(_ id: BrowserTabID) {
        inspectors[id] = nil
        surfaceViewers[id] = nil
        surfaceViewerSync[id] = nil
    }

    /// Ends the inspectors of hosts up to launch `through` (nil: all): `host.lost` of that host, `ready` of the next. One
    /// opened on a newer host (its `ready` not folded yet) stays.
    func clearInspectors(through launch: Int?) async {
        for (id, state) in inspectors where Self.inspectorEnded(launch: state.launch, through: launch) { await clearInspector(id) }
    }

    static func inspectorEnded(launch: Int, through: Int?) -> Bool { through.map { launch <= $0 } ?? true }

    // MARK: Host events

    /// An event of a tab's inspector surface: its context, end, viewer notices and popups; anything else is dropped (a
    /// surface is never page state, and its native UI is refused host-side).
    func foldSurface(_ event: BrowserHostEvent, tab id: BrowserTabID) async {
        // The old surface's close trailing a page crash (already cleared): never the inspector opened since.
        if event.event == BrowserHostEventName.inspectorClosed, event.data["reason"] == BrowserHostInspectorClosedReason.crashed.rawValue,
           crashClosesPending.remove(id) != nil { return }
        guard inspectors[id] != nil, let session = hostTabs[id] else { return }
        switch event.event {
        case BrowserHostEventName.ctx:
            inspectors[id]?.contextID = event.data["id"].flatMap(UInt32.init)
            if inspectors[id]?.isOpen == true { await publishInspector(id) }
        case BrowserHostEventName.inspectorClosed:
            await clearInspector(id)
        case BrowserHostEventName.cursor, BrowserHostEventName.text, BrowserHostEventName.keyUnhandled:
            guard let kind = BrowserViewerKind(hostEvent: event) else { return }
            await store.publishNotice(.browserViewer(BrowserViewerEvent(sessionID: session, tabID: id, kind: kind, surface: .inspector)))
        case BrowserHostEventName.popup:
            // A link the person clicked in DevTools (source, request URL): a new tab of theirs. The host's page policy
            // already refused (`blocked`) what it must; http(s) only (`BrowserTabs.validate`, never a local file: a page's
            // DevTools must not open one, ADR 0022). Placed right after the inspected tab.
            guard event.data["blocked"] == nil, event.data["gesture"] == "true", let url = event.data["url"], !BrowserTabs.isLocalFile(url),
                  (try? BrowserTabs.validate(url: url, allowEmpty: false)) != nil else { return }
            _ = try? await store.openBrowserTab(url: url, region: nil, in: session, newID: BrowserTabID(host: session.host), after: id)
        default:
            break
        }
    }
}
