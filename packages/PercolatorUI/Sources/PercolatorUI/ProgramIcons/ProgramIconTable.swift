import SwiftUI
import Synchronization

/// `ProgramIconData.table` by program name, read once.
enum ProgramIconTable {
    static let icons: [String: ProgramIcon] = {
        var icons: [String: ProgramIcon] = [:]
        for line in ProgramIconData.table.split(separator: "\n") {
            guard let entry = entry(line) else { continue }
            for program in entry.programs { icons[program] = entry.icon }
        }
        return icons
    }()

    /// One table line; nil when malformed.
    static func entry(_ line: Substring) -> (programs: [String], icon: ProgramIcon)? {
        let fields = line.split(separator: "|", omittingEmptySubsequences: false)
        guard fields.count == 3, !fields[2].isEmpty else { return nil }
        let programs = fields[0].split(separator: " ").map(String.init)
        guard let first = programs.first else { return nil }
        if fields[1] == "symbol" { return (programs, .symbol(String(fields[2]))) }
        guard fields[1].count == 6, fields[1].allSatisfy(\.isHexDigit), let rgb = UInt32(fields[1], radix: 16) else { return nil }
        return (programs, .logo(ProgramLogo(id: first, rgb: rgb, path: String(fields[2]))))
    }
}

/// A logo's outline, read from the generated table's absolute M/L/C/Z commands.
enum ProgramLogoPath {
    private static let cache = Mutex<[String: Path]>([:])

    /// `logo`'s path in its 24 x 24 box, parsed once per logo.
    static func path(of logo: ProgramLogo) -> Path {
        if let hit = cache.withLock({ $0[logo.id] }) { return hit }
        let path = parse(logo.path) ?? Path()
        cache.withLock { $0[logo.id] = path }
        return path
    }

    /// Nil when malformed.
    static func parse(_ data: String) -> Path? {
        var path = Path()
        var words = data.split(separator: " ")[...]
        guard words.first == "M" else { return nil }
        func points(_ count: Int) -> [CGPoint]? {
            let numbers = words.prefix(2 * count).compactMap { Double($0) }.filter(\.isFinite)
            guard numbers.count == 2 * count else { return nil }
            words = words.dropFirst(2 * count)
            return (0..<count).map { CGPoint(x: numbers[2 * $0], y: numbers[2 * $0 + 1]) }
        }
        while let command = words.popFirst() {
            switch command {
            case "M":
                guard let to = points(1) else { return nil }
                path.move(to: to[0])
            case "L":
                guard let to = points(1) else { return nil }
                path.addLine(to: to[0])
            case "C":
                guard let to = points(3) else { return nil }
                path.addCurve(to: to[2], control1: to[0], control2: to[1])
            case "Z": path.closeSubpath()
            default: return nil
            }
        }
        return path
    }
}
