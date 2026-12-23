import Foundation
import Observation
import PercolatorClient
import PercolatorProtocol

/// The queue's actions (#746 Mac footer, #708 iOS sheet and job screen). Run Next prioritizes the job's session; Cancel
/// drops a waiting job at once and, on a running one, sets `stopping` so the view asks first. A refusal goes to
/// `onError` (the window's or sheet's alert).
@MainActor @Observable
public final class SlotQueueActions {
    public let slots: SlotQueue
    /// A running job whose Cancel was tapped, awaiting the confirmation.
    public var stopping: SlotJob?
    /// A simulator whose Shut Down needs the confirmation.
    public var shuttingDown: SlotSimulatorShutdownRequest?
    /// The simulators asked to shut down and not answered yet: another ask changes nothing.
    public private(set) var shutdownsInFlight: Set<String> = []
    @ObservationIgnored private let onError: @MainActor (String) -> Void

    public init(slots: SlotQueue, onError: @escaping @MainActor (String) -> Void) {
        self.slots = slots
        self.onError = onError
    }

    /// Stopping a running job kills a build or test run: asked first. A waiting one is dropped at once.
    public nonisolated static func asksBeforeCancelling(_ job: SlotJob) -> Bool { job.state == .running }

    /// Show Session's target: `job`'s session only while this client knows it (#746). Asked when the button is drawn
    /// and again when tapped: the session may be gone by then.
    public nonisolated static func shownSession(_ job: SlotJob, isKnown: (SessionID) -> Bool) -> SessionID? {
        job.sessionID.flatMap { isKnown($0) ? $0 : nil }
    }

    public func runNext(_ job: SlotJob) async {
        guard let session = job.sessionID else { return }
        do { try await slots.prioritize(session) } catch { onError(ErrorMessage.text(for: error)) }
    }

    public func requestCancel(_ job: SlotJob) async {
        guard Self.asksBeforeCancelling(job) else { return await cancel(job) }
        stopping = job
    }

    /// An idle simulator of Percolator's goes down at once; an in-use or outside one sets `shuttingDown` so the view asks
    /// first (the daemon never does). `usedBy`: its session's name.
    public func requestShutDown(_ simulator: BootedSimulator, usedBy: String?) async {
        guard let prompt = SlotSimulatorShutdownPrompt(simulator, usedBy: usedBy) else { return await shutDown(simulator.udid) }
        shuttingDown = SlotSimulatorShutdownRequest(udid: simulator.udid, prompt: prompt)
    }

    /// `request` = the one the dialog was shown for (see `confirmStop`).
    public func confirmShutDown(_ request: SlotSimulatorShutdownRequest) async {
        shuttingDown = nil
        await shutDown(request.udid)
    }

    public func keep(_ simulator: BootedSimulator) async {
        do {
            try await slots.keepSimulator(simulator.udid, minutes: SimulatorKeep.defaultMinutes)
        } catch { onError(ErrorMessage.text(for: error)) }
    }

    private func shutDown(_ udid: String) async {
        guard shutdownsInFlight.insert(udid).inserted else { return }
        defer { shutdownsInFlight.remove(udid) }
        do { try await slots.shutDownSimulator(udid) } catch { onError(ErrorMessage.text(for: error)) }
    }

    /// Drops a stale prompt: the job left the queue (finished or cancelled elsewhere), or the queue isn't live.
    public func reconcile(snapshot: SlotSnapshot, isLive: Bool) {
        if let request = shuttingDown, !isLive || snapshot.simulators?.contains(where: { $0.udid == request.udid }) != true {
            shuttingDown = nil
        }
        guard let job = stopping else { return }
        if !isLive || !snapshot.jobs.contains(where: { $0.id == job.id }) { stopping = nil }
    }

    /// Stops `job`, the one the dialog was shown for: SwiftUI clears `stopping` when the dialog dismisses, before the
    /// button's task runs, so the job comes from the dialog, never from `stopping`.
    public func confirmStop(_ job: SlotJob) async {
        stopping = nil
        await cancel(job)
    }

    private func cancel(_ job: SlotJob) async {
        do { try await slots.cancel(job) } catch { onError(ErrorMessage.text(for: error)) }
    }
}

/// A Shut Down waiting for its confirmation.
public struct SlotSimulatorShutdownRequest: Equatable, Sendable, Identifiable {
    public let udid: String
    public let prompt: SlotSimulatorShutdownPrompt

    public var id: String { udid }

    public init(udid: String, prompt: SlotSimulatorShutdownPrompt) {
        self.udid = udid
        self.prompt = prompt
    }
}

/// What a job's own screen offers (#708, iOS): only while the job is in a live queue. Pure.
public struct SlotJobActions: Equatable, Sendable {
    public enum Cancel: Equatable, Sendable {
        /// A running job: asks first (`SlotQueueActions.asksBeforeCancelling`).
        case stop
        /// A waiting job: leaves the queue at once.
        case remove

        public var title: String {
            switch self {
            case .stop: String(localized: "Stop", bundle: #bundle)
            case .remove: String(localized: "Remove", bundle: #bundle)
            }
        }
    }

    /// The job's session, when this client knows it.
    public let showSession: SessionID?
    /// A waiting job with a session.
    public let runNext: Bool
    public let cancel: Cancel?

    /// `job` = the queue snapshot's job of that id (nil: it left the queue, or a recent run).
    public init(job: SlotJob?, isLive: Bool, sessionKnown: Bool) {
        guard let job, isLive else {
            showSession = nil
            runNext = false
            cancel = nil
            return
        }
        showSession = SlotQueueActions.shownSession(job) { _ in sessionKnown }
        runNext = job.state == .waiting && job.sessionID != nil
        cancel = SlotQueueActions.asksBeforeCancelling(job) ? .stop : .remove
    }

    public var isEmpty: Bool { showSession == nil && !runNext && cancel == nil }
}
