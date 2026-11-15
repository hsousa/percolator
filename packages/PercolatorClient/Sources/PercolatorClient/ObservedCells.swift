import Observation

/// One observable value per key: a reader of one key is woken only when that key's value changes, never by a write to
/// another key or of an equal value (one `@Observable` property would wake every reader on any write). A cell is made
/// on first read or on a first non-`empty` write and lives as long as this object (keys are few: sessions on a host).
@MainActor
public final class ObservedCells<Key: Hashable, Value: Equatable> {
    @Observable @MainActor
    final class Cell {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private var cells: [Key: Cell] = [:]
    private let empty: Value

    public init(empty: Value) {
        self.empty = empty
    }

    /// The keys that have a cell (tests).
    var keys: Set<Key> { Set(cells.keys) }

    public subscript(key: Key) -> Value {
        cell(key).value
    }

    public func set(_ key: Key, _ value: Value) {
        if let cell = cells[key] {
            if cell.value != value { cell.value = value }
        } else if value != empty {
            cells[key] = Cell(value)
        }
    }

    /// Recomputes every cell; only the changed ones are written.
    public func updateAll(_ value: (Key) -> Value) {
        for (key, cell) in cells {
            let next = value(key)
            if cell.value != next { cell.value = next }
        }
    }

    private func cell(_ key: Key) -> Cell {
        if let cell = cells[key] { return cell }
        let cell = Cell(empty)
        cells[key] = cell
        return cell
    }
}
