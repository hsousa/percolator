import Foundation
import PercolatorProtocol

/// Requests over the host's stored conversations.
extension DaemonClient {
    /// `history.search` (#870): one page of hits. The daemon runs one search at a time; cancelling only stops waiting.
    public func searchHistory(_ params: HistorySearchParams) async throws -> HistorySearchResults {
        switch try await request(.historySearch(params)) {
        case .historySearch(let results): return results
        case .failure(let error): throw error
        default: throw ClientError.unexpectedResponse
        }
    }
}
