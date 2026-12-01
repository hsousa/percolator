import Foundation
import PercolatorProtocol

/// A session's spawn plan waiting for the person (#1069): what the plan card shows.
public struct PendingSpawnPlan: Hashable, Sendable, Identifiable {
    public var sessionID: SessionID
    public var sessionName: String
    public var plan: SpawnPlan
    /// The names of the projects its items start sessions in, when not the asking session's (#1132, ADR 0034); a project
    /// the client doesn't know has no entry.
    public var projectNames: [ProjectID: String]

    public var id: String { plan.id }
    /// The card's identity: the plan and the items it lists. A plan that gains an item is a new card (re-armed), so
    /// Allow never covers a session the person wasn't shown.
    public var cardKey: String { ([plan.id] + plan.items.map(\.id)).joined(separator: "|") }

    public init(sessionID: SessionID, sessionName: String, plan: SpawnPlan, projectNames: [ProjectID: String] = [:]) {
        self.sessionID = sessionID
        self.sessionName = sessionName
        self.plan = plan
        self.projectNames = projectNames
    }
}

extension DaemonStore {
    /// Rebuilds `pendingSpawnPlans` from the sessions; assigns only when it differs (no needless wake).
    func refreshPendingSpawnPlans() {
        let stillPending = answeringSpawnPlans.filter { id in sessionStore.values.contains { $0.plan?.id == id && $0.plan?.isPending == true } }
        if stillPending != answeringSpawnPlans { answeringSpawnPlans = stillPending }
        let plans = sessionStore.values
            .compactMap { session -> PendingSpawnPlan? in
                guard session.status != .archived, let plan = session.plan, plan.isPending, !answeringSpawnPlans.contains(plan.id) else { return nil }
                // The daemon stores a project only for an item outside the session's own (ADR 0034).
                let names = Dictionary(plan.items.compactMap { item in item.projectID.flatMap { id in project(id).map { (id, $0.name) } } }) { first, _ in first }
                return PendingSpawnPlan(sessionID: session.id, sessionName: session.name, plan: plan, projectNames: names)
            }
            .sorted { $0.plan.requestedAt == $1.plan.requestedAt ? $0.id < $1.id : $0.plan.requestedAt < $1.plan.requestedAt }
        if plans != pendingSpawnPlans { pendingSpawnPlans = plans }
    }

    /// Answers a pending plan (`session.plan.answer`, person-only). The card leaves at once and stays gone until the upsert
    /// that ends the plan (pruned in `refreshPendingSpawnPlans`); a failed answer shows it again while the session still
    /// holds that pending plan (a `notFound` one was answered elsewhere: the upsert ends it).
    public func answerSpawnPlan(_ pending: PendingSpawnPlan, _ answer: SpawnApprovalAnswer) async throws {
        answeringSpawnPlans.insert(pending.id)
        refreshPendingSpawnPlans()
        do {
            let response = try await send(.sessionPlanAnswer(SpawnPlanAnswerParams(sessionID: pending.sessionID, planID: pending.plan.id, answer: answer, itemIDs: pending.plan.items.map(\.id))))
            guard case .accepted = response else { throw ClientError.unexpectedResponse }
        } catch {
            answeringSpawnPlans.remove(pending.id)
            refreshPendingSpawnPlans()
            throw error
        }
    }

    /// Ends the session's plan (`session.revokePlan`, person-only): its agent asks again for any session it still needs.
    public func revokeSpawnPlan(sessionID: SessionID) async throws {
        _ = try await send(.sessionRevokePlan(SessionTarget(sessionID: sessionID)))
    }

    /// Interrupts the turn of every agent in the session (`session.stop`, #439); terminals keep running. The session's
    /// change arrives with its upsert.
    public func stopSession(_ id: SessionID) async throws {
        guard case .session = try await send(.sessionStop(SessionTarget(sessionID: id))) else { throw ClientError.unexpectedResponse }
    }

    /// The project's plan approval override (`project.setPlanApproval`, person-only); nil = the host's setting. The
    /// project arrives with its upsert.
    public func setProjectPlanApproval(projectID: ProjectID, _ value: PlanApproval?) async throws {
        _ = try await send(.projectSetPlanApproval(ProjectPlanApprovalParams(projectID: projectID, value: value)))
    }

    /// Detaches `confirmation.child` from its parent (`session.detach`, person-only), then puts it where the person
    /// dropped it (`confirmation.placement`, sidebar ops). A failed detach sends nothing more; a failed placement
    /// leaves the child detached where it was (the error is thrown, the detach stands).
    public func detachSession(_ confirmation: DetachConfirmation) async throws {
        _ = try await send(.sessionDetach(SessionTarget(sessionID: confirmation.child)))
        if !confirmation.placement.isEmpty { try await applySidebar(confirmation.placement) }
    }
}
