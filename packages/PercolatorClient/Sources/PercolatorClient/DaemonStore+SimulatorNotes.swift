import Foundation
import PercolatorProtocol

/// A simulator tab and the session holding it.
public struct SimulatorTabKey: Hashable, Sendable {
    public let session: SessionID
    public let tab: SimulatorTabID

    public init(session: SessionID, tab: SimulatorTabID) {
        self.session = session
        self.tab = tab
    }
}

/// What notes on an app in a simulator ask of the daemon (`DaemonStore`; a fake in tests).
@MainActor
public protocol SimulatorNotesSource: AnyObject {
    func session(_ id: SessionID) -> Session?
    /// +1 per daemon link: changes made meanwhile sent this client no event.
    var linkGeneration: Int { get }
    /// What the device shows. Needs this client's hold on it (`SimulatorSession`).
    func simulatorUITree(_ device: SimulatorDeviceParams) async throws -> SimulatorUITree
    func simulatorNotesEvents(for tab: SimulatorTabID) -> AsyncStream<SimulatorNotes>
    func simulatorNotes(of target: SimulatorNotesTarget) async throws -> SimulatorNotes
    func addSimulatorNote(_ params: SimulatorNoteAddParams) async throws -> PromptNote
    func editSimulatorNote(_ params: SimulatorNoteEditParams) async throws
    func removeSimulatorNote(_ target: SimulatorNoteTarget) async throws
    func setSimulatorNotesAgent(_ params: SimulatorNoteAgentParams) async throws
    func sendSimulatorNotes(_ params: SimulatorNoteSendParams) async throws
}

/// Notes on apps in simulators (#1648, ADR 0069), as page notes: plain requests; a tab's notes come back as the event
/// `simulator.notes`.
extension DaemonStore: SimulatorNotesSource {
    /// Whether the connected daemon keeps notes on simulators: UI hides them otherwise.
    public var supportsSimulatorNotes: Bool { supports(method: "simulator.notes.add") }

    public func simulatorUITree(_ device: SimulatorDeviceParams) async throws -> SimulatorUITree {
        guard case .simulatorUITree(let tree) = try await send(.simulatorUITree(device), holdingTopicOf: device.sessionID)
        else { throw ClientError.unexpectedResponse }
        return tree
    }

    public func simulatorNotesEvents(for tab: SimulatorTabID) -> AsyncStream<SimulatorNotes> { simulatorNotesStreams.stream(for: tab) }

    public func simulatorNotes(of target: SimulatorNotesTarget) async throws -> SimulatorNotes {
        guard case .simulatorNotes(let notes) = try await send(.simulatorNotesList(target), holdingTopicOf: target.sessionID)
        else { throw ClientError.unexpectedResponse }
        return notes
    }

    public func addSimulatorNote(_ params: SimulatorNoteAddParams) async throws -> PromptNote {
        guard case .simulatorNote(let note) = try await send(.simulatorNotesAdd(params), holdingTopicOf: params.sessionID)
        else { throw ClientError.unexpectedResponse }
        return note
    }

    public func editSimulatorNote(_ params: SimulatorNoteEditParams) async throws {
        try await sendAccepted(.simulatorNotesEdit(params), of: params.sessionID)
    }

    public func removeSimulatorNote(_ target: SimulatorNoteTarget) async throws {
        try await sendAccepted(.simulatorNotesRemove(target), of: target.sessionID)
    }

    public func setSimulatorNotesAgent(_ params: SimulatorNoteAgentParams) async throws {
        try await sendAccepted(.simulatorNotesSetAgent(params), of: params.sessionID)
    }

    public func sendSimulatorNotes(_ params: SimulatorNoteSendParams) async throws {
        try await sendAccepted(.simulatorNotesSend(params), of: params.sessionID)
    }

    private func sendAccepted(_ request: Request, of session: SessionID) async throws {
        guard case .accepted = try await send(request, holdingTopicOf: session) else { throw ClientError.unexpectedResponse }
    }
}
