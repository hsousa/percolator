/// Lowercase ASCII `[a-z0-9-]` slug suitable for folder and branch names.
public enum Slug {
    public static func make(_ text: String, fallback: String = "session") -> String {
        var result = ""
        var lastWasDash = false
        for scalar in text.lowercased().unicodeScalars {
            switch scalar.value {
            case 0x61 ... 0x7A, 0x30 ... 0x39:
                result.unicodeScalars.append(scalar)
                lastWasDash = false
            default:
                if !lastWasDash, !result.isEmpty {
                    result.append("-")
                    lastWasDash = true
                }
            }
        }
        while result.hasSuffix("-") {
            result.removeLast()
        }
        return result.isEmpty ? fallback : result
    }
}
