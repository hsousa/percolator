import Foundation
import PercolatorProtocol
import Testing
@testable import Percolator_Dev

@MainActor @Suite(.timeLimit(.minutes(1))) struct BannerTextTests {
    private static let project = ProjectID(host: HostID(rawValue: "mac"), local: "p")

    private func status(_ state: TrustState, items: Int) -> ProjectTrustStatus {
        ProjectTrustStatus(
            projectID: Self.project, state: state, hash: "h",
            items: (0..<items).map { TrustItem(file: ".percolator.json", key: "k\($0)", value: "v") }
        )
    }

    @Test func trustBannerPluralisesTheCommandCount() {
        #expect(TrustBanner.message(status(.untrusted, items: 1)) == "This repo wants to run 1 command. It is ignored until you approve it.")
        #expect(TrustBanner.message(status(.untrusted, items: 3)) == "This repo wants to run 3 commands. They are ignored until you approve them.")
    }

    @Test func trustBannerSaysWhenApprovedCommandsChanged() {
        #expect(TrustBanner.message(status(.changed, items: 2)).hasPrefix("This repo's commands changed"))
    }
}
