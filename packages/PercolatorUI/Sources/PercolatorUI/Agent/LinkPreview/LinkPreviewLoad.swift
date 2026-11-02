import Foundation
import PercolatorClient

/// What a card shows as it appears: the cached outcome at once (nil: loading); on a miss, the lookup's answer, unless the
/// card stopped wanting it meanwhile (dismissed, task cancelled).
@MainActor enum LinkPreviewLoad {
    static func load(
        _ url: URL, cached: (URL) -> LinkPreviewCache.Outcome?, lookup: (URL) async -> LinkPreviewCache.Outcome,
        isWanted: () -> Bool, emit: (LinkPreviewCache.Outcome?) -> Void
    ) async {
        let hit = cached(url)
        emit(hit)
        guard hit == nil else { return }
        let answer = await lookup(url)
        guard isWanted() else { return }
        emit(answer)
    }
}
