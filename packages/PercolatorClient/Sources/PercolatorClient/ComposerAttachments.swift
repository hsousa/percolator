import Foundation
import PercolatorProtocol

/// A composer draft's attachments (#130). The strip owns them; tokens in the text only place them. Pure value type.
public struct ComposerAttachments: Hashable, Sendable, Codable {
    public enum ItemState: Hashable, Sendable { case uploading(Double), ready, failed(UploadFailure), missing }

    public struct Item: Hashable, Sendable, Identifiable {
        public var number: Int
        public var token: UploadToken?
        public var info: AttachmentInfo?
        public var name: String
        public var kind: AttachmentKind
        public var size: Int64?
        public var state: ItemState
        /// The size an image is sent at (#271); nil for files and items from before it.
        public var imageSize: ImageSizePreset?
        /// The stored full-size image a daemon-side resize derives from (a simulator screenshot, #271); nil for uploads.
        public var sourceID: AttachmentID?

        public var id: Int { number }
        public var tokenText: String { ComposerAttachments.tokenText(number, kind: kind) }
        public var isError: Bool {
            switch state {
            case .failed, .missing: true
            case .uploading, .ready: false
            }
        }
    }

    /// `full`: `AttachmentLimits.maxPerPrompt` items already; `exhausted`: no numbers left (`maxNumber`).
    public enum AddOutcome: Hashable, Sendable {
        case added(Item), full, exhausted

        public var item: Item? {
            if case .added(let item) = self { item } else { nil }
        }
    }

    public enum Placement: Hashable, Sendable { case placed, detached }
    public enum Sendability: Hashable, Sendable { case empty, ready, waitingForUploads, blocked(errorCount: Int) }

    public struct Total: Hashable, Sendable {
        public var count: Int
        public var bytes: Int64
        public var of: Int
        public init(count: Int, bytes: Int64, of: Int) { self.count = count; self.bytes = bytes; self.of = of }
    }

    public private(set) var items: [Item] = []
    /// Only grows (also across `remove` and `restore`): a number is never reused in a draft.
    public private(set) var nextNumber = 1

    public init() {}

    public var isEmpty: Bool { items.isEmpty }
    public static let maxNumber = 1_000_000

    /// An attachment token: (whole, `Image`|`File`, digits). The one token rule: the composer field's chips and the
    /// transcript's token runs (PercolatorUI) match with it too. Computed: `Regex` isn't `Sendable`, so a stored static trips
    /// strict concurrency.
    public static var tokenRegex: Regex<(Substring, Substring, Substring)> { /\[(Image|File) #(\d+)\]/ }
    private static var missing: Regex<(Substring, Substring)> { /No attachment ([0-9a-f]+)/ }

    public static func tokenText(_ number: Int, kind: AttachmentKind) -> String {
        kind == .image ? "[Image #\(number)]" : "[File #\(number)]"
    }

    /// The numbers of the tokens in `text`, in order of appearance (duplicates and strays included).
    public static func numbers(in text: String) -> [Int] {
        text.matches(of: tokenRegex).compactMap { Int($0.output.2) }
    }

    public func item(_ number: Int) -> Item? { items.first { $0.number == number } }

    /// `.full` at `AttachmentLimits.maxPerPrompt` items, `.exhausted` once the numbers ran out (`maxNumber`). `text` is the draft's current
    /// text: `nextNumber` first moves past every token number in it, so a typed `[Image #5]` is never auto-placed later.
    public mutating func add(
        name: String, kind: AttachmentKind, size: Int64?, token: UploadToken, text: String = "", imageSize: ImageSizePreset? = nil
    ) -> AddOutcome {
        guard items.count < AttachmentLimits.maxPerPrompt else { return .full }
        moveNextNumberPastStrays(in: text)
        guard nextNumber <= Self.maxNumber else { return .exhausted }
        let item = Item(number: nextNumber, token: token, info: nil, name: name, kind: kind, size: size, state: .uploading(0),
                        imageSize: kind == .image ? imageSize : nil)
        nextNumber += 1
        items.append(item)
        return .added(item)
    }

    /// Moves `nextNumber` past the token numbers of `text` (strays), so a typed token is never auto-placed later. Only
    /// numbers up to `maxNumber - maxPerPrompt` count: a hostile huge one must not use up the numbers a full draft needs.
    private mutating func moveNextNumberPastStrays(in text: String) {
        let window = Self.maxNumber - AttachmentLimits.maxPerPrompt
        if let stray = Self.numbers(in: text).filter({ $0 <= window }).max() { nextNumber = max(nextNumber, stray + 1) }
    }

    /// Edit of a queued prompt (`currentText` = the composer text it joins, its strays are skipped like in `add`): its attachments (ready, with info) join the draft under fresh numbers and the text's
    /// tokens follow. Every other token number in `text` (attachment without info, over the limit, stray) is renumbered to a
    /// fresh number without an item (burned: a stray forever, so it never places one of the draft's own items).
    /// `skipped` counts the queued attachments that didn't come along.
    @discardableResult public mutating func restore(_ taken: [PromptAttachment], text: String, currentText: String = "") -> (text: String, skipped: Int) {
        moveNextNumberPastStrays(in: currentText)
        var renumbered: [Int: Int] = [:]
        var kinds: [Int: AttachmentKind] = [:]
        var skipped = 0
        for attachment in taken {
            guard items.count < AttachmentLimits.maxPerPrompt, nextNumber <= Self.maxNumber, let info = attachment.info else {
                skipped += 1
                continue
            }
            renumbered[attachment.number] = nextNumber
            kinds[nextNumber] = info.kind
            items.append(Item(number: nextNumber, token: nil, info: info, name: info.name, kind: info.kind, size: info.size, state: .ready))
            nextNumber += 1
        }
        var burned: [Int: Int] = [:]
        let out = text.replacing(Self.tokenRegex) { match in
            guard let old = Int(match.output.2) else { return String(match.output.0) }
            let word = String(match.output.1)
            if let new = renumbered[old], let kind = kinds[new] { return Self.tokenText(new, kind: kind) }
            if let fresh = burned[old] { return "[\(word) #\(fresh)]" }
            let fresh = min(nextNumber, Self.maxNumber + 1) // past every item number once the numbers ran out
            if nextNumber <= Self.maxNumber { nextNumber += 1 }
            burned[old] = fresh
            return "[\(word) #\(fresh)]"
        }
        return (out, skipped)
    }

    /// Deletes the item and every token of it, with one space before each token when there is one.
    public mutating func remove(_ number: Int, from text: String) -> String {
        items.removeAll { $0.number == number }
        var result = text
        while let match = result.matches(of: Self.tokenRegex).first(where: { Int($0.output.2) == number }) {
            var range = match.range
            if range.lowerBound > result.startIndex, result[result.index(before: range.lowerBound)] == " " {
                range = result.index(before: range.lowerBound)..<range.upperBound
            } else if range.upperBound < result.endIndex, result[range.upperBound] == " " {
                range = range.lowerBound..<result.index(after: range.upperBound) // at the start: take the space after
            }
            result.removeSubrange(range)
        }
        return result
    }

    /// A token naming the item's number, with either word, places it.
    public func placement(in text: String) -> [Int: Placement] {
        let present = Set(Self.numbers(in: text))
        return Dictionary(uniqueKeysWithValues: items.map { ($0.number, present.contains($0.number) ? .placed : .detached) })
    }

    /// Placed items, each once, in order of first appearance.
    private func placedItems(_ text: String) -> [Item] {
        var seen = Set<Int>()
        return Self.numbers(in: text).compactMap { number in
            guard seen.insert(number).inserted else { return nil }
            return item(number)
        }
    }

    /// Items removed for a send that was refused, back under their own numbers, in number order.
    public mutating func putBack(_ taken: [Item]) {
        let held = Set(items.map(\.number))
        items = (items + taken.filter { !held.contains($0.number) }).sorted { $0.number < $1.number }
    }

    public func outgoing(_ text: String) -> [PromptAttachment] {
        placedItems(text).compactMap { item in
            guard item.state == .ready, let info = item.info else { return nil }
            return PromptAttachment(number: item.number, id: info.id)
        }
    }

    public func sendability(_ text: String) -> Sendability {
        let placed = placedItems(text)
        let errors = placed.filter(\.isError).count
        if errors > 0 { return .blocked(errorCount: errors) }
        if placed.contains(where: { if case .uploading = $0.state { true } else { false } }) { return .waitingForUploads }
        if placed.isEmpty, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        return .ready
    }

    public func total(_ text: String) -> Total {
        let placed = placedItems(text)
        return Total(count: placed.count, bytes: placed.reduce(0) { $0 + ($1.info?.size ?? $1.size ?? 0) }, of: items.count)
    }

    public mutating func apply(_ states: [UploadToken: UploadState]) {
        for index in items.indices {
            guard let token = items[index].token, let state = states[token] else { continue }
            switch state {
            case .uploading(let fraction): items[index].state = .uploading(fraction)
            case .ready(let info):
                items[index].info = info
                items[index].kind = info.kind
                items[index].state = .ready
            case .failed(let failure): items[index].state = .failed(failure)
            }
        }
    }

    /// Item `number` is `imageSize` of the stored full image `source` (a simulator screenshot the daemon resized, #271).
    public mutating func setSource(_ number: Int, _ source: AttachmentID, imageSize: ImageSizePreset) {
        guard let index = items.firstIndex(where: { $0.number == number }) else { return }
        items[index].sourceID = source
        items[index].imageSize = imageSize
    }

    /// Item `number` has no size to choose (#271): an upload that turned out not to be a resizable image, or one already
    /// within every preset.
    public mutating func clearImageSize(_ number: Int) {
        guard let index = items.firstIndex(where: { $0.number == number }) else { return }
        items[index].imageSize = nil
    }

    /// A size change of item `number` started (#271): it uploads (or derives) anew at `preset`, its stored copy no longer
    /// counts. Returns what it was, for `endResize` to put back on failure.
    @discardableResult
    public mutating func beginResize(_ number: Int, to preset: ImageSizePreset) -> Item? {
        guard let index = items.firstIndex(where: { $0.number == number }) else { return nil }
        let before = items[index]
        items[index].imageSize = preset
        items[index].info = nil
        items[index].state = .uploading(0)
        return before
    }

    /// A daemon-side resize answered: `info` is the item's stored copy now; nil puts `before` back (a failed resize leaves
    /// the item as it was). Ignored when the item is gone or another size was asked for meanwhile.
    public mutating func endResize(_ number: Int, preset: ImageSizePreset, info: AttachmentInfo?, before: Item) {
        guard let index = items.firstIndex(where: { $0.number == number }), items[index].imageSize == preset,
              items[index].state == .uploading(0) else { return }
        guard let info else {
            items[index] = before
            return
        }
        items[index].info = info
        items[index].size = info.size
        items[index].state = .ready
    }

    public mutating func markMissing(_ id: AttachmentID) {
        for index in items.indices where items[index].info?.id == id { items[index].state = .missing }
    }

    /// The id in the daemon's `No attachment <hex>` refusal.
    public static func missingID(in error: ProtocolError) -> AttachmentID? {
        guard error.code == .attachmentNotFound else { return nil }
        return error.message.matches(of: missing).lazy.compactMap { AttachmentID(rawValue: String($0.output.1)) }.first
    }

    // MARK: Codable — only ready items persist (an upload can't resume after a relaunch).

    private enum CodingKeys: String, CodingKey { case items, nextNumber }
    private struct Stored: Codable {
        var number: Int
        var info: AttachmentInfo
        var imageSize: ImageSizePreset?
        var sourceID: AttachmentID?
    }
    private struct LossyStored: Decodable {
        let value: Stored?
        init(from decoder: any Decoder) { value = try? Stored(from: decoder) }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let stored = ((try? container.decodeIfPresent([LossyStored].self, forKey: .items)) ?? nil)?.compactMap(\.value) ?? []
        var seen = Set<Int>()
        items = stored.compactMap { entry in
            guard (1...Self.maxNumber).contains(entry.number), seen.insert(entry.number).inserted else { return nil }
            return Item(
                number: entry.number, token: nil, info: entry.info, name: entry.info.name, kind: entry.info.kind,
                size: entry.info.size, state: .ready, imageSize: entry.imageSize, sourceID: entry.sourceID)
        }
        .prefix(AttachmentLimits.maxPerPrompt).map { $0 }
        let storedNext = (try? container.decodeIfPresent(Int.self, forKey: .nextNumber)) ?? nil
        nextNumber = max(min(storedNext ?? 1, Self.maxNumber + 1), (items.map(\.number).max() ?? 0) + 1)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let ready = items.compactMap { item in
            item.state == .ready ? item.info.map { Stored(number: item.number, info: $0, imageSize: item.imageSize, sourceID: item.sourceID) } : nil
        }
        try container.encode(ready, forKey: .items)
        try container.encode(nextNumber, forKey: .nextNumber)
    }
}
