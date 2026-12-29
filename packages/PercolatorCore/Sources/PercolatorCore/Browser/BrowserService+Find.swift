import Foundation
import PercolatorProtocol

/// Find in a tab's page (`browser.find`): the person's, on the host's own `find` op (never `cdp`).
extension BrowserService {
    /// Looking for text is no person driving the page: an agent keeps the tab.
    func find(_ params: BrowserFindParams) async throws -> BrowserFound {
        guard params.text.utf8.count <= BrowserFindParams.maxTextBytes else {
            throw ProtocolError(code: .invalidRequest, message: "Text to find is at most \(BrowserFindParams.maxTextBytes) bytes")
        }
        var args = ["text": params.text]
        if params.back == true { args["back"] = "true" }
        let request = BrowserHostRequest(op: BrowserHostOp.find, tab: params.tabID.local, args: args)
        let reply = try await perform(params.tabID, origin: .person, takesOver: false, needsHostTab: true) { client, _ in
            try await client.send(request)
        }
        guard let count = reply?.result?["count"].flatMap(Int.init), let active = reply?.result?["active"].flatMap(Int.init),
              count >= 0, active >= 0 else {
            throw ProtocolError(code: .browserUnavailable, message: "The browser didn't say what it found")
        }
        return BrowserFound(count: count, active: min(active, count))
    }
}
