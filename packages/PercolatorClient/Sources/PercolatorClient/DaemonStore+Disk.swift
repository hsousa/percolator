import Foundation
import PercolatorProtocol

extension DaemonStore {
    /// `disk.usage` (#804, ADR 0017): the project's disk use, from the daemon's cache unless `refresh` (or nothing is
    /// cached). Plain request; progress arrives as `diskScanProgress`. Throws `ProtocolError`.
    public func diskUsage(_ id: ProjectID, refresh: Bool = false) async throws -> DiskUsage {
        guard case .diskUsage(let usage) = try await send(.diskUsage(DiskUsageParams(projectID: id, refresh: refresh))) else {
            throw ClientError.unexpectedResponse
        }
        return usage
    }

    /// `disk.skipped` (#1734): what the project's cleanup rules match but never delete. Throws `ProtocolError`.
    public func skippedByCleanup(_ id: ProjectID) async throws -> DiskSkipped {
        guard case .diskSkipped(let skipped) = try await send(.diskSkipped(DiskSkippedParams(projectID: id))) else {
            throw ClientError.unexpectedResponse
        }
        return skipped
    }

    /// `disk.reclaim` (#804): `dryRun` lists the candidates with sizes (`items` nil = all); otherwise deletes `items`.
    /// Plain request; throws `ProtocolError`.
    public func reclaimDisk(_ id: ProjectID, dryRun: Bool, items: [DiskReclaimItem]? = nil) async throws -> DiskReclaimResult {
        guard case .diskReclaim(let result) = try await send(.diskReclaim(DiskReclaimParams(projectID: id, dryRun: dryRun, items: items))) else {
            throw ClientError.unexpectedResponse
        }
        return result
    }
}
