import Foundation
@testable import PercolatorCore

extension ConfigLoader {
    /// An untracked local file whose gated items are approved as they are now (the daemon wrote them or the person trusted them).
    func approvedLocal(_ root: URL) -> LocalLayer {
        .person(approvedHash: loadWithTrust(repositoryRoot: root, localLayer: .person(approvedHash: nil), approvedHash: nil).trust.local.hash)
    }

    /// `load` with an approved untracked local file (`approvedLocal`).
    func loadApprovingLocal(repositoryRoot root: URL) -> (config: ResolvedConfig, issues: [ConfigIssue]) {
        load(repositoryRoot: root, localLayer: approvedLocal(root))
    }
}
