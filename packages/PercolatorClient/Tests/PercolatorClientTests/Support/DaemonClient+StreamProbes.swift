import Foundation
import PercolatorProtocol
@testable import PercolatorClient

extension DaemonClient {
    /// #1093: one stream in each registry `deinit` ends (lanes open through their API). Each probe returns once its
    /// stream has ended. A new registry in `finishStreams`/`deinit` gets one here too.
    func openOneStreamOfEachKind(session: SessionID, agent: AgentID, terminal: TerminalID) -> [String: @Sendable () async -> Void] {
        func probe<Element: Sendable>(_ stream: AsyncStream<Element>) -> @Sendable () async -> Void {
            { for await _ in stream {} }
        }
        var probes: [String: @Sendable () async -> Void] = [:]
        let (diff, diffEnd) = AsyncStream.makeStream(of: DiffSummary.self)
        diffStreams[DiffStreamKey(session: session, scope: .session)] = DiffSubscription(continuation: diffEnd)
        probes["diff"] = probe(diff)
        let (slots, slotsEnd) = AsyncStream.makeStream(of: SlotSnapshot.self)
        slotStream = SlotSubscription(continuation: slotsEnd)
        probes["slots"] = probe(slots)
        let (timeline, timelineEnd) = AsyncStream.makeStream(of: SlotTimelineDelta.self)
        slotTimelineStreams["xcode:1"] = SlotTimelineSubscription(continuation: timelineEnd)
        probes["slotTimeline"] = probe(timeline)
        let (files, filesEnd) = AsyncStream.makeStream(of: FilesChanged.self)
        filesStreams[session] = FilesSubscription(continuation: filesEnd)
        probes["files"] = probe(files)
        let (watch, watchEnd) = AsyncStream.makeStream(of: FileChange.self)
        fileWatchStreams[FileWatchKey(session: session, path: "a")] = watchEnd
        probes["fileWatch"] = probe(watch)
        let (editor, editorEnd) = AsyncStream.makeStream(of: EditorEvent.self)
        editorStreams[EditorStreamKey(session: session, bufferID: "b")] = editorEnd
        probes["editor"] = probe(editor)
        let (opening, openingEnd) = AsyncStream.makeStream(of: EditorEvent.self)
        pendingEditorOpens[.max] = PendingEditorOpen(session: session, continuation: openingEnd)
        probes["editorOpen"] = probe(opening)
        let (ports, portsEnd) = AsyncStream.makeStream(of: PortsSnapshot.self)
        portsStreams[session] = portsEnd
        probes["ports"] = probe(ports)
        let (simulator, simulatorEnd) = AsyncStream.makeStream(of: SimulatorState.self)
        simulatorFollowers[session] = SimulatorFollowers(streams: [UUID(): simulatorEnd])
        probes["simulator"] = probe(simulator)
        let (notifications, notificationsEnd) = AsyncStream.makeStream(of: HostNotification.self)
        notificationStream = notificationsEnd
        probes["notifications"] = probe(notifications)
        let buffer = TerminalEventBuffer(byteCapacity: 1)
        terminalStreams[.max] = TerminalStreamState(terminal: terminal, buffer: buffer)
        probes["terminal"] = probe(buffer.events)
        let (agentStream, agentEnd) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        agentStreams[agent] = AgentSubscription(continuation: agentEnd, capacity: 1, watermark: 0)
        probes["agent"] = probe(agentStream)
        let (pendingAgent, pendingAgentEnd) = AsyncStream.makeStream(of: AgentStreamEvent.self)
        pendingAgentStreams[agent] = PendingAgentSubscription(requestID: .max, continuation: pendingAgentEnd, capacity: 1)
        probes["pendingAgent"] = probe(pendingAgent)
        return probes
    }
}
