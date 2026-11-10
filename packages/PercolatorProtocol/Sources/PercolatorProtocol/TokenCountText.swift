import Foundation

/// A token count as people read it: "950", "8.1k", "119k", "1.5M" (one decimal below 10 of the unit).
/// Shared by the status bar and the daemon's compaction notice so both say the same number.
public enum TokenCountText {
    public static func compact(_ count: Int) -> String {
        func compact(_ value: Double, _ suffix: String) -> String {
            let rounded = value < 10 ? (value * 10).rounded() / 10 : value.rounded()
            let text = rounded == rounded.rounded() ? String(Int(rounded)) : String(format: "%.1f", rounded)
            return text + suffix
        }
        if count >= 1_000_000 { return compact(Double(count) / 1_000_000, "M") }
        if count >= 1000 { return compact(Double(count) / 1000, "k") }
        return String(count)
    }
}
