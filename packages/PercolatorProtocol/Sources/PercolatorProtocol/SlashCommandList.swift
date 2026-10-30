import Foundation

/// Slash command names as Claude reports them, made safe to keep and send: a leading `/` dropped, empty names, names over
/// `maxNameBytes` UTF-8 bytes and names with control (Cc) or format (Cf: bidi overrides, zero-width characters) characters
/// skipped whole (unlike `DeviceName`, which strips them: a command name with one is not the name Claude means, so it is not
/// offered), duplicates dropped (the first kept), at most `maxCount`. Added in 35 (#197).
public enum SlashCommandList {
    public static let maxCount = 512
    public static let maxNameBytes = 128

    public static func sanitized(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for raw in names {
            guard result.count < maxCount else { break }
            let name = raw.hasPrefix("/") ? String(raw.dropFirst()) : raw
            guard !name.isEmpty, name.utf8.count <= maxNameBytes,
                  !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control || $0.properties.generalCategory == .format }),
                  seen.insert(name).inserted else { continue }
            result.append(name)
        }
        return result
    }
}
