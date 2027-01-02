import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// `disk.usage` / `disk.reclaim` from a tool (#810, ADR 0018): its own session only, `automatic` items only.
extension ToolScopeRoutingTests {
    @Test func diskUsageOfItsOwnSessionIsAllowed() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let response = await scoped(rig, .diskUsage(DiskUsageParams(projectID: rig.mine.projectID, sessionID: rig.mine.id)))
        guard case .diskUsage(let usage) = response else { Issue.record("expected diskUsage, got \(response)"); return }
        #expect(usage.checkouts.map(\.sessionIDs).allSatisfy { $0.contains(rig.mine.id) })
    }

    @Test func diskUsageOfTheProjectOrAnotherSessionIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let project = rig.mine.projectID
        expectDenied(await scoped(rig, .diskUsage(DiskUsageParams(projectID: project))))
        expectDenied(await scoped(rig, .diskUsage(DiskUsageParams(projectID: project, refresh: true))))
        expectDenied(await scoped(rig, .diskUsage(DiskUsageParams(projectID: project, sessionID: rig.other.id))))
        let elsewhere = ProjectID(host: ManagerFixture.host, local: "elsewhere")
        expectDenied(await scoped(rig, .diskUsage(DiskUsageParams(projectID: elsewhere, sessionID: rig.mine.id))))
    }

    /// #1734: `project_settings` names what the project's rules skip.
    @Test func whatCleanupSkipsInItsOwnProjectIsAllowed() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        guard case .diskSkipped(let skipped) = await scoped(rig, .diskSkipped(DiskSkippedParams(projectID: rig.mine.projectID))) else {
            Issue.record("expected diskSkipped")
            return
        }
        #expect(skipped == DiskSkipped(paths: []))
    }

    @Test func diskReclaimOfItsOwnSessionsDeclaredRulesIsAllowed() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let request = Request.diskReclaim(DiskReclaimParams(
            projectID: rig.mine.projectID, dryRun: true, items: [DiskReclaimItem(kind: .automatic)], sessionID: rig.mine.id))
        guard case .diskReclaim(let result) = await scoped(rig, request) else { Issue.record("expected diskReclaim"); return }
        #expect(result.entries.map(\.item) == [DiskReclaimItem(kind: .automatic)])
    }

    @Test func diskReclaimBeyondItsOwnSessionsDeclaredRulesIsDenied() async throws {
        let rig = try await Self.rig()
        defer { rig.f.temp.remove() }
        let project = rig.mine.projectID
        let automatic = DiskReclaimItem(kind: .automatic)
        func reclaim(_ items: [DiskReclaimItem]?, session: SessionID?, project: ProjectID = project, dryRun: Bool = false) -> Request {
            .diskReclaim(DiskReclaimParams(projectID: project, dryRun: dryRun, items: items, sessionID: session))
        }
        let denied: [Request] = [
            reclaim([automatic], session: nil),
            reclaim(nil, session: nil, dryRun: true),
            reclaim([automatic], session: rig.other.id),
            reclaim([automatic], session: rig.mine.id, project: ProjectID(host: ManagerFixture.host, local: "elsewhere")),
            reclaim(nil, session: rig.mine.id, dryRun: true),
            reclaim([], session: rig.mine.id),
            reclaim([automatic, DiskReclaimItem(kind: .freeSlot, path: "/tmp/x")], session: rig.mine.id),
            reclaim([DiskReclaimItem(kind: .slotBuildOutput, path: rig.f.repo.path)], session: rig.mine.id),
            reclaim([DiskReclaimItem(kind: .simulatorCaches, udid: "U")], session: rig.mine.id, dryRun: true),
        ]
        for request in denied { expectDenied(await scoped(rig, request), "\(request)") }
    }
}
