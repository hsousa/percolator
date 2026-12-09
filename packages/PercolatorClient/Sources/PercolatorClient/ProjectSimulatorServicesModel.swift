import Foundation
import Observation
import PercolatorProtocol

/// A project settings page's simulator services (#1323): the last `project.simulatorServices` answer and what the last
/// change does. Reads and writes may answer out of order (each runs a sync and an entitlement scan): only the newest
/// request's answer is applied.
@MainActor @Observable
public final class ProjectSimulatorServicesModel {
    public typealias Request = @MainActor (_ set: [String: Bool]?, _ unset: [String]?) async throws -> SimulatorServicesState

    /// Nil until the first answer.
    public private(set) var state: SimulatorServicesState?
    /// After a change: which booted simulators restart once free (`SimulatorServicesPresentation.projectApplies`);
    /// cleared once a reload finds none pending.
    public private(set) var applies: String?
    /// The first read's refusal while nothing is shown; nil once an answer arrives.
    public private(set) var failure: (any Error)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let request: Request

    public init(request: @escaping Request) {
        self.request = request
    }

    public convenience init(store: DaemonStore, project: ProjectID) {
        self.init { set, unset in try await store.projectSimulatorServices(project, set: set, unset: unset) }
    }

    /// A read (on appear, and when the host's defaults change).
    public func load() async {
        generation += 1
        let mine = generation
        do {
            let answer = try await request(nil, nil)
            guard mine == generation else { return }
            state = answer
            failure = nil
            if !answer.devices.contains(where: \.rebootPending) { applies = nil }
        } catch {
            guard mine == generation, state == nil else { return }
            failure = error
        }
    }

    /// A change from `SimulatorServicesPresentation.projectChange`. Throws the daemon's refusal (the window's alert shows it).
    public func write(_ change: SimulatorServicesPresentation.ProjectChange) async throws {
        generation += 1
        let mine = generation
        let answer = try await request(change.set.isEmpty ? nil : change.set, change.unset.isEmpty ? nil : change.unset)
        guard mine == generation else { return }
        state = answer
        failure = nil
        applies = SimulatorServicesPresentation.projectApplies(answer)
    }
}
