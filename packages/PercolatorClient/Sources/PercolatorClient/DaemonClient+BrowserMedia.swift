import Foundation
import PercolatorProtocol

/// What a media session needs of the connection (DaemonClient conforms; tests fake it).
public protocol BrowserMediaSource: AnyObject, Sendable {
    func attachBrowserMedia(_ params: BrowserMediaAttachParams) async throws -> BrowserMediaAttached
    func detachBrowserMedia(_ params: BrowserMediaDetachParams) async throws
    func openBrowserMediaLane(streamID: UInt32, epoch: UInt32, sink: any SimulatorFrameSink) async -> BrowserMediaLane
    func closeBrowserMediaLane(_ lane: BrowserMediaLane) async
    func sendRemoteInput(_ params: BrowserInputParams) async throws -> BrowserSelection?
    /// `browser.geometry` (#418: the inspector surface's pane size only; a remote viewer never resizes the page).
    func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport
}

extension DaemonClient: BrowserMediaSource {
    /// `browser.media.attach` (#317): the stream id (video class 01, shared with simulator lanes) and the epoch.
    public func attachBrowserMedia(_ params: BrowserMediaAttachParams) async throws -> BrowserMediaAttached {
        switch try await request(.browserMediaAttach(params)) {
        case .browserMedia(let attached): return attached
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func detachBrowserMedia(_ params: BrowserMediaDetachParams) async throws {
        switch try await request(.browserMediaDetach(params)) {
        case .accepted: return
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    public func setBrowserGeometry(_ params: BrowserGeometryParams) async throws -> BrowserViewport {
        switch try await request(.browserGeometry(params)) {
        case .browserViewport(let viewport): return viewport
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// `browser.input` with `remote`: `copy`/`cut` answer the selection, everything else nil.
    public func sendRemoteInput(_ params: BrowserInputParams) async throws -> BrowserSelection? {
        switch try await request(.browserInput(params)) {
        case .accepted: return nil
        case .browserSelection(let selection): return selection
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }

    /// A lane on the stream `streamID` (from `browser.media.attach`) feeding `sink`. Not started: call `start()`.
    /// Video data frames route to browser lanes before simulator lanes (the daemon allocates both from one id space).
    /// A lane already open on that id is replaced: it ends `.superseded` with nothing sent (a re-attach supersedes the
    /// stream daemon-side). On a closed client the lane is returned ended `.connectionLost`.
    public func openBrowserMediaLane(streamID: UInt32, epoch: UInt32, sink: any SimulatorFrameSink) -> BrowserMediaLane {
        let lane = BrowserMediaLane(
            streamID: streamID, epoch: epoch, sink: sink,
            receiptClock: { DispatchTime.now().uptimeNanoseconds / 1000 },
            send: { [weak self] message in
                guard let self else { return }
                try? await self.sendRaw(message.frame(streamID: streamID))
            }
        )
        if isClosed {
            lane.finish(.connectionLost)
            return lane
        }
        browserMediaLanes.updateValue(lane, forKey: streamID)?.finish(.superseded)
        return lane
    }

    /// Unroutes the lane if it still owns its id and sends `stop(.normal)` (the daemon detaches) when it was started and
    /// not ended by the daemon; the lane ends `.ended(.detached)` (unless already ended).
    public func closeBrowserMediaLane(_ lane: BrowserMediaLane) async {
        if browserMediaLanes[lane.streamID] === lane {
            browserMediaLanes[lane.streamID] = nil
            await lane.sendStop()
        }
        lane.end(.detached)
    }

    /// A data frame on a video stream a browser lane owns: to that lane (undecodable bytes ignored). False = not a
    /// browser stream (the caller tries simulator lanes).
    func deliverBrowserMedia(_ data: TerminalData) -> Bool {
        guard let lane = browserMediaLanes[data.streamID] else { return false }
        if let message = SimulatorLaneMessage(data: data) { lane.enqueue(message) }
        return true
    }

    /// A video-class data frame (01 ids, shared by browser and simulator streams): browser lanes first.
    func deliverVideo(_ data: TerminalData) {
        if !deliverBrowserMedia(data) { deliverSimulatorLane(data) }
    }

    /// `browser.media.ended`: the lane on that id ends with the daemon's reason; unknown ids are ignored.
    func endBrowserMedia(_ ended: BrowserMediaEnded) {
        guard let lane = browserMediaLanes.removeValue(forKey: ended.streamID) else { return }
        lane.end(ended.reason)
    }

    /// Connection teardown: every lane ends `.connectionLost`.
    func finishBrowserMediaLanes() {
        let lanes = browserMediaLanes.values
        browserMediaLanes.removeAll()
        for lane in lanes { lane.finish(.connectionLost) }
    }
}
