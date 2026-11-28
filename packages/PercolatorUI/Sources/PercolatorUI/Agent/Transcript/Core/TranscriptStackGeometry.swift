import CoreGraphics

/// The item column of a host that places its own cells (#984: the iOS collection view's layout; the Mac table keeps its
/// own rects): each item's top from the heights above it under a top inset, what lies at an offset, the items a band
/// overlaps. Heights are the core's (`TranscriptHostCore.height(ofItem:)`), never measured; a negative one counts as 0.
struct TranscriptStackGeometry: Equatable {
    var topInset: Double = 0
    private(set) var heights: [Double] = []
    /// `ends[i]` = the bottom of item `i` below the inset (prefix sums): tops and searches are O(1) / O(log n).
    private var ends: [Double] = []

    init(topInset: Double = 0, heights: [Double] = []) {
        self.topInset = topInset
        replace(heights: heights)
    }

    var count: Int { heights.count }
    var contentHeight: Double { topInset + (ends.last ?? 0) }

    /// Item `index`'s top; one past the end: the content's bottom; before the first: the first's.
    func top(ofItem index: Int) -> Double {
        guard index > 0, !ends.isEmpty else { return topInset }
        return topInset + ends[min(index, ends.count) - 1]
    }

    func height(ofItem index: Int) -> Double { heights.indices.contains(index) ? heights[index] : 0 }

    func rect(ofItem index: Int, width: Double) -> CGRect {
        CGRect(x: 0, y: top(ofItem: index), width: width, height: height(ofItem: index))
    }

    func hit(atOffset y: Double) -> TranscriptViewportHit {
        if y < topInset { return heights.isEmpty ? .none : .above }
        let index = firstEnding(after: y - topInset)
        return index < count ? .item(index) : .none
    }

    /// The items overlapping `top..<bottom` (touching an edge only: outside).
    func items(from top: Double, to bottom: Double) -> Range<Int> {
        guard bottom > top else {
            let index = firstEnding(after: top - topInset)
            return index ..< index
        }
        let first = firstEnding(after: top - topInset)
        var last = first
        while last < count, self.top(ofItem: last) < bottom { last += 1 }
        return first ..< max(first, last)
    }

    /// The first item whose bottom lies past `y` (below the inset): the item holding `y`, zero-height items skipped.
    private func firstEnding(after y: Double) -> Int {
        var low = 0, high = ends.count
        while low < high {
            let mid = (low + high) / 2
            if ends[mid] > y { high = mid } else { low = mid + 1 }
        }
        return low
    }

    /// Items' new heights by index (out of range: ignored); only what follows the first moves.
    mutating func setHeights(_ changes: [Int: Double]) {
        var first: Int?
        for (index, height) in changes where heights.indices.contains(index) {
            heights[index] = max(0, height)
            first = min(first ?? index, index)
        }
        guard let first else { return }
        var end = first > 0 ? ends[first - 1] : 0
        for index in first ..< count {
            end += heights[index]
            ends[index] = end
        }
    }

    /// Every item replaced (an applied diff), the inset kept.
    mutating func replace(heights: [Double]) {
        self.heights = heights.map { max(0, $0) }
        var end = 0.0
        ends = self.heights.map { height in
            end += height
            return end
        }
    }
}
