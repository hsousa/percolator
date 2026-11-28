import Foundation
import Slots

/// The tags of `VMImagePlan.sourceRepository` (ADR 0031): an anonymous pull token, then `tags/list` page by page. No
/// download; nil when anything fails (the caller fails open). `XCSLOT_VM_TAGS_FILE` (tests): a `tags/list` body instead.
enum VMRegistry {
    static let tagsFileVariable = "XCSLOT_VM_TAGS_FILE"
    static let requestTimeout: TimeInterval = 15

    static func tags(environment: [String: String]) -> [String]? {
        if let file = environment[tagsFileVariable], !file.isEmpty {
            return FileManager.default.contents(atPath: file).flatMap { VMImagePlan.parse(tagList: $0) }
        }
        return VMImagePlan.readTags { url, token in
            fetch(url, token: token).map { ($0.data, $0.response.value(forHTTPHeaderField: "Link")) }
        }
    }

    private final class Answer: @unchecked Sendable {
        var value: (data: Data, response: HTTPURLResponse)?
    }

    /// One GET, 200 only. The CLI is synchronous: waits on the session's queue.
    private static func fetch(_ url: URL, token: String?) -> (data: Data, response: HTTPURLResponse)? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let answer = Answer()
        let done = DispatchSemaphore(value: 0)
        let task = URLSession.shared.dataTask(with: request) { data, response, _ in
            if let data, let http = response as? HTTPURLResponse, http.statusCode == 200 { answer.value = (data, http) }
            done.signal()
        }
        task.resume()
        if done.wait(timeout: .now() + requestTimeout + 5) == .timedOut {
            task.cancel()
            return nil
        }
        return answer.value
    }
}
