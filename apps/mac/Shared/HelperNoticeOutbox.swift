import PercolatorUI

/// Posts the helper's notices once macOS allows it: the permission question can stay open for minutes, and a notice taken
/// back or replaced meanwhile must not appear (#1573).
@MainActor
final class HelperNoticeOutbox {
    struct Center {
        /// Asks at the first notice; answered at once afterwards.
        var authorize: @MainActor () async throws -> Bool
        var add: @MainActor (HelperNotice) async throws -> Void
        /// Pending and delivered ones.
        var remove: @MainActor ([String]) -> Void
        var failed: @MainActor (any Error) -> Void
    }

    private let center: Center
    /// The post under way or done for each identifier; none once taken back.
    private var current: [String: Int] = [:]
    private var posts = 0

    init(center: Center) { self.center = center }

    func post(_ notice: HelperNotice) async {
        posts += 1
        let post = posts
        current[notice.identifier] = post
        do {
            guard try await center.authorize(), current[notice.identifier] == post else { return }
            try await center.add(notice)
            if current[notice.identifier] == nil { center.remove([notice.identifier]) }
        } catch {
            center.failed(error)
        }
    }

    func retract(_ identifiers: [String]) {
        for identifier in identifiers { current[identifier] = nil }
        center.remove(identifiers)
    }
}
