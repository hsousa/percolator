import Foundation
import SlotsClient

/// `<root>/sim-checkouts.json` (#1517, ADR 0059): per checkout, the off-list its new private simulators start with. Its own
/// file: an older xcslot rewriting `sims.json` would drop the field. Written under `.sims.lock`. An unreadable file or entry
/// = nothing stored (the built-in defaults).
extension SimRegistry {
    private struct CheckoutServices: Codable {
        struct Checkout: Codable {
            var off: [String]
        }

        private struct Lossy: Decodable {
            let value: Checkout?
            init(from decoder: any Decoder) throws { value = try? Checkout(from: decoder) }
        }

        var checkouts: [String: Checkout]

        init(checkouts: [String: Checkout]) { self.checkouts = checkouts }

        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let lossy = (try? c.decodeIfPresent([String: Lossy].self, forKey: .checkouts)) ?? [:]
            checkouts = lossy.compactMapValues(\.value)
        }
    }

    var checkoutsFile: URL { root.appending(path: "sim-checkouts.json") }

    /// Every checkout's stored off-list.
    public func checkoutServices() -> [String: [String]] {
        guard let data = StoreFiles.read(checkoutsFile, limit: StoreFiles.maxSimsBytes),
              let stored = try? StoreCoding.decoder().decode(CheckoutServices.self, from: data) else { return [:] }
        return stored.checkouts.mapValues(\.off)
    }

    /// Stores `worktree`'s off-list (nil = the built-in defaults) and drops the lists of checkouts that are gone
    /// (`worktreeIsGone`: never one on an unmounted volume).
    public func setCheckoutServices(
        worktree: String, off: [String]?, isDirectory: (String) -> Bool = SimRegistry.mayBeDirectory
    ) throws {
        // The daemon sends every open checkout's: the defaults create no store.
        if off == nil, !FileManager.default.fileExists(atPath: checkoutsFile.path) { return }
        try StoreFiles.createDirectory(root)
        try FileLock.withLock(at: lockPath) {
            try StoreFiles.sweepTemps(in: root)
            var lists = checkoutServices()
            lists[worktree] = off
            lists = lists.filter { !Self.worktreeIsGone($0.key, isDirectory: isDirectory) }
            let stored = CheckoutServices(checkouts: lists.mapValues { CheckoutServices.Checkout(off: $0) })
            try StoreFiles.writeAtomically(try StoreCoding.encoder().encode(stored), to: checkoutsFile)
        }
    }
}
