import Foundation

/// A `codex --version` answer: `codex-cli X.Y.Z`, optionally with a prerelease suffix (`0.166.0-alpha.3`).
struct CodexVersion: Equatable, Sendable, Comparable, CustomStringConvertible {
    var major: Int
    var minor: Int
    var patch: Int
    /// The text after `-` (`alpha.3`), nil for a release.
    var prerelease: String?

    init(_ major: Int, _ minor: Int, _ patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    var description: String {
        "\(major).\(minor).\(patch)" + (prerelease.map { "-\($0)" } ?? "")
    }

    /// The version `output` (what `--version` printed; the first non-empty line is read) names, nil for anything that isn't
    /// `codex-cli <major>.<minor>.<patch>[-prerelease]`.
    static func parse(_ output: String) -> CodexVersion? {
        guard let line = output.split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }) else { return nil }
        let words = line.split(whereSeparator: \.isWhitespace)
        guard words.count == 2, words[0] == "codex-cli" else { return nil }
        let core = words[1].split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = core[0].split(separator: ".", omittingEmptySubsequences: false)
        guard numbers.count == 3 else { return nil }
        let parsed = numbers.compactMap { part -> Int? in
            part.allSatisfy(\.isASCII) && part.allSatisfy(\.isNumber) ? Int(part) : nil
        }
        guard parsed.count == 3 else { return nil }
        var prerelease: String?
        if core.count == 2 {
            let text = String(core[1])
            guard !text.isEmpty, text.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
            prerelease = text
        }
        return CodexVersion(parsed[0], parsed[1], parsed[2], prerelease: prerelease)
    }

    /// Semver order: a prerelease sorts below its release; two prereleases of one release compare as text.
    static func < (lhs: CodexVersion, rhs: CodexVersion) -> Bool {
        let left = [lhs.major, lhs.minor, lhs.patch]
        let right = [rhs.major, rhs.minor, rhs.patch]
        if left != right { return left.lexicographicallyPrecedes(right) }
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, _): return false
        case (_?, nil): return true
        case let (a?, b?): return a < b
        }
    }
}
