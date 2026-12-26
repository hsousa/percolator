/// How `xcodebuild` names a parallel-testing clone (#1361): xcslot slims them, the daemon mutes them (#1612).
public enum SlotsSimClones {
    /// `Clone <n> of <name>` -> `<name>`.
    public static func sourceName(cloneName: String) -> String? {
        guard cloneName.hasPrefix("Clone ") else { return nil }
        let rest = cloneName.dropFirst("Clone ".count)
        guard let space = rest.firstIndex(of: " ") else { return nil }
        let number = rest[..<space]
        guard !number.isEmpty, number.allSatisfy(\.isASCII), number.allSatisfy(\.isNumber) else { return nil }
        let tail = rest[space...]
        guard tail.hasPrefix(" of ") else { return nil }
        let name = tail.dropFirst(" of ".count)
        return name.isEmpty ? nil : String(name)
    }
}
