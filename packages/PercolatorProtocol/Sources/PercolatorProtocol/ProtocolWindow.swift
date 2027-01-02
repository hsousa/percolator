/// One peer's accepted protocol range (ADR 0036): it speaks `current` and talks to any peer whose `current` is at least
/// `minimumPeer`. THE compatibility rule for the daemon gate, clients and the remote connector.
public struct ProtocolWindow: Hashable, Sendable {
    public let current: Int
    public let minimumPeer: Int
    /// A peer that sent no floor (it predates the window, < 163): it talks only to its own `current`.
    public let isExact: Bool

    /// `minimumPeer` nil (a peer that predates the window) means exact match: `minimumPeer` reads `current` and a newer
    /// peer is refused too. A floor above `current` (hostile) is cut to `current`.
    public init(current: Int, minimumPeer: Int?) {
        self.current = current
        self.minimumPeer = min(minimumPeer ?? current, current)
        isExact = minimumPeer == nil
    }

    /// Which side of a refused connection must update.
    public enum Outdated: Sendable, Hashable {
        /// This build is older than the peer's floor.
        case this
        /// The peer is older than this build's floor.
        case peer
    }

    /// nil when the two windows overlap (each `current` is at least the other's floor), else the side below the other's
    /// floor (the peer first when both are). With an exact peer on either side, the older `current` is outdated.
    public func outdated(against peer: ProtocolWindow) -> Outdated? {
        if isExact || peer.isExact, current != peer.current { return current < peer.current ? .this : .peer }
        if peer.current < minimumPeer { return .peer }
        if current < peer.minimumPeer { return .this }
        return nil
    }

    public func accepts(_ peer: ProtocolWindow) -> Bool { outdated(against: peer) == nil }

    /// A decoded floor: anything below 1 is malformed and reads nil.
    static func floor(_ raw: Int?) -> Int? { raw.flatMap { $0 > 0 ? $0 : nil } }
}

/// A request method added after the oldest peer this build accepts (ADR 0036). Clients never send a method to a peer
/// whose `current` is below its `since` (`DaemonClient` refuses it locally with `unsupported`); UI hides what it reaches.
/// `ProtocolWindowGuardTests` demands an entry for every method pinned after `ProtocolVersion.minimumPeer`.
public struct ProtocolFeature: Hashable, Sendable {
    public let method: String
    public let since: Int

    public init(method: String, since: Int) {
        self.method = method
        self.since = since
    }

    /// One entry per request method added after the frozen floor (#1166); empty while `current` is still the floor.
    public static let all: [ProtocolFeature] = [
        ProtocolFeature(method: "slots.simulatorSamples", since: 180),
        ProtocolFeature(method: "slots.simulatorShutdown", since: 181),
        ProtocolFeature(method: "simulator.keep", since: 182),
        ProtocolFeature(method: "slots.simulatorKeep", since: 182),
        ProtocolFeature(method: "slots.simulatorScreenshot", since: 183),
        ProtocolFeature(method: "simulator.services", since: 185),
        ProtocolFeature(method: "project.simulatorServices", since: 186),
        ProtocolFeature(method: "session.runSetup", since: 191),
        ProtocolFeature(method: "project.settings", since: 196),
        ProtocolFeature(method: "terminal.theme", since: 197),
        ProtocolFeature(method: "panel.open", since: 202),
        ProtocolFeature(method: "panel.setState", since: 202),
        ProtocolFeature(method: "panel.act", since: 202),
        ProtocolFeature(method: "panel.view", since: 202),
        ProtocolFeature(method: "panel.trust", since: 203),
        ProtocolFeature(method: "panel.refresh", since: 205),
        ProtocolFeature(method: "panel.list", since: 209),
        ProtocolFeature(method: "panel.check", since: 209),
        ProtocolFeature(method: "panel.render.answer", since: 211),
        ProtocolFeature(method: "panel.catalog", since: 213),
        ProtocolFeature(method: "simulator.pointer", since: 223),
        ProtocolFeature(method: "panel.customize", since: 224),
        ProtocolFeature(method: "panel.compare", since: 224),
        ProtocolFeature(method: "panel.keepCustomized", since: 224),
        ProtocolFeature(method: "panel.resetToBundled", since: 224),
        ProtocolFeature(method: "agent.create", since: 225),
        ProtocolFeature(method: "agent.close", since: 225),
        ProtocolFeature(method: "agent.reopen", since: 225),
        ProtocolFeature(method: "agent.rename", since: 225),
        ProtocolFeature(method: "project.setPanelSetting", since: 228),
        ProtocolFeature(method: "mergeQueue.submit", since: 235),
        ProtocolFeature(method: "mergeQueue.status", since: 235),
        ProtocolFeature(method: "mergeQueue.remove", since: 235),
        ProtocolFeature(method: "mergeQueue.pause", since: 235),
        ProtocolFeature(method: "mergeQueue.resume", since: 235),
        ProtocolFeature(method: "mergeQueue.log", since: 235),
        ProtocolFeature(method: "mergeQueue.answerConsent", since: 235),
        ProtocolFeature(method: "mergeQueue.forgetConsent", since: 235),
        ProtocolFeature(method: "mergeQueue.setArchiveWhenLanded", since: 235),
        ProtocolFeature(method: "mergeQueue.updateFolder", since: 237),
        ProtocolFeature(method: "panel.choices", since: 238),
        ProtocolFeature(method: "simulator.setSound", since: 243),
        ProtocolFeature(method: "project.openWorkspace", since: ProtocolVersion.projectWorkspaces),
        ProtocolFeature(method: "browser.notes.lookup", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.list", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.add", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.edit", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.remove", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.clear", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.setAgent", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "browser.notes.send", since: ProtocolVersion.pageNotes),
        ProtocolFeature(method: "simulator.notes.list", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "simulator.notes.add", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "simulator.notes.edit", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "simulator.notes.remove", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "simulator.notes.clear", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "simulator.notes.setAgent", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "simulator.notes.send", since: ProtocolVersion.simulatorNotes),
        ProtocolFeature(method: "browser.setKeepAwake", since: ProtocolVersion.browserSleep),
        ProtocolFeature(method: "browser.sleepPicture", since: ProtocolVersion.browserSleep),
        ProtocolFeature(method: "browser.find", since: ProtocolVersion.browserFind),
        ProtocolFeature(method: "panel.image", since: ProtocolVersion.panelImages),
        ProtocolFeature(method: "panel.setImageHost", since: ProtocolVersion.panelImages),
        ProtocolFeature(method: "browser.setHeld", since: ProtocolVersion.browserHold),
        ProtocolFeature(method: "panel.setColumns", since: ProtocolVersion.panelTables),
        ProtocolFeature(method: "agent.toolResults", since: ProtocolVersion.toolResultsOnDemand),
        ProtocolFeature(method: "host.checkDestination", since: ProtocolVersion.projectDestination),
        ProtocolFeature(method: "project.setUp", since: ProtocolVersion.projectSetup),
        ProtocolFeature(method: "project.dismissSetup", since: ProtocolVersion.projectSetup),
        ProtocolFeature(method: "project.testSetup", since: ProtocolVersion.projectSetup),
        ProtocolFeature(method: "disk.skipped", since: ProtocolVersion.diskSkipped),
        ProtocolFeature(method: "project.resetName", since: ProtocolVersion.projectIdentity),
        ProtocolFeature(method: "project.clone", since: ProtocolVersion.projectClone),
        ProtocolFeature(method: "project.cancelClone", since: ProtocolVersion.projectClone),
        ProtocolFeature(method: "project.dismissSetupChange", since: ProtocolVersion.setupChanges),
        ProtocolFeature(method: "project.recordSetup", since: ProtocolVersion.setupChanges),
        ProtocolFeature(method: "project.create", since: ProtocolVersion.projectCreate),
        ProtocolFeature(method: "host.repositories", since: ProtocolVersion.hostRepositories),
        ProtocolFeature(method: "session.requestProject", since: ProtocolVersion.projectRequests),
        ProtocolFeature(method: "session.answerProjectRequest", since: ProtocolVersion.projectRequests),
        ProtocolFeature(method: "host.usedRepositories", since: ProtocolVersion.hostUsedRepositories),
    ]

    /// Whether a peer speaking `peerVersion` knows `method`: true for any method without an entry in `table`.
    public static func isSupported(method: String, byPeer peerVersion: Int, in table: [ProtocolFeature] = all) -> Bool {
        table.first { $0.method == method }.map { peerVersion >= $0.since } ?? true
    }

    /// The local `unsupported` refusal for sending `request` to a peer speaking `peerVersion`, nil when it may go.
    public static func refusal(for request: Request, peerVersion: Int, in table: [ProtocolFeature] = all) -> ProtocolError? {
        let method = request.method
        guard !isSupported(method: method, byPeer: peerVersion, in: table) else { return nil }
        return ProtocolError(code: .unsupported, message: "The host's Percolator is too old for \(method)")
    }
}

/// Thrown while decoding a request whose method this build doesn't know (the daemon answers it `unsupported`, never
/// `invalidRequest`: a newer client missed a `ProtocolFeature` gate, the request itself may be fine).
public struct UnknownRequestMethod: Error, Hashable, Sendable {
    public let method: String
}
