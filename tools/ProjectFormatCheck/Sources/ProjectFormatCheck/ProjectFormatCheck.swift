import Foundation
import XcodeProjectFormat

/// Checks one `project.xcproj` (ADR 0011).
public enum ProjectFormatCheck {
    /// What Xcode would write for `data`: decoded and re-encoded by Apple's own encoder.
    public static func canonicalForm(of data: Data) throws -> Data {
        try XCSchema.Project(jsonRepresentation: data).jsonRepresentation()
    }

    /// First line where `data` differs from its canonical form (1-based, with both lines), nil when canonical.
    public static func firstNonCanonicalLine(in data: Data) throws -> String? {
        let canonical = try canonicalForm(of: data)
        guard canonical != data else { return nil }
        // Both decode (the canonical form came from `data`), so differing bytes mean a differing line or line count.
        let have = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        let want = String(decoding: canonical, as: UTF8.self).components(separatedBy: "\n")
        let index = zip(have, want).enumerated().first { $0.element.0 != $0.element.1 }?.offset ?? min(have.count, want.count)
        func line(_ lines: [String]) -> String { index < lines.count ? lines[index].debugDescription : "<end of file>" }
        return "line \(index + 1): \(line(have)), canonical: \(line(want))"
    }

    /// Package names the project references: a local package's last path component, a remote one's repository name.
    public static func packageNames(in data: Data) throws -> Set<String> {
        let project = try XCSchema.Project(jsonRepresentation: data)
        return Set(project.packages.map { package in
            switch package.location {
            case let .local(local):
                return URL(filePath: local.path).lastPathComponent
            case let .remote(remote):
                let name = URL(string: remote.repositoryURL)?.lastPathComponent ?? remote.repositoryURL
                return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
            }
        })
    }
}
