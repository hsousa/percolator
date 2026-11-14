/// Values by key, at most `capacity` (min 1): an entry stays until a newer insert passes the bound, then the least
/// recently used goes. Deterministic on purpose: `NSCache` may evict right after an insert (#593), and a preview
/// re-rendered without bytes relies on its decoded image still being there.
struct DecodedImageLRU<Value> {
    let capacity: Int
    private var values: [String: Value] = [:]
    /// Keys, least recently used first.
    private var order: [String] = []

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    var count: Int { values.count }

    /// The value for `key`, marking it most recently used.
    mutating func value(for key: String) -> Value? {
        guard let value = values[key] else { return nil }
        touch(key)
        return value
    }

    mutating func insert(_ value: Value, for key: String) {
        if values.updateValue(value, forKey: key) != nil {
            touch(key)
            return
        }
        order.append(key)
        while order.count > capacity { values[order.removeFirst()] = nil }
    }

    private mutating func touch(_ key: String) {
        guard let index = order.firstIndex(of: key), index != order.count - 1 else { return }
        order.remove(at: index)
        order.append(key)
    }
}
