import Foundation
import PercolatorProtocol

/// Where a project's name or icon comes from, as its settings say it (#1729): read from the project's files, which it then
/// follows, set by the person, or the repo's shared icon.
public struct ProjectIdentitySource: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case automatic, person, shared }

    public let kind: Kind
    /// "From productName in package.json"; nil for the person's own.
    public let detail: String?

    /// Use Automatic gives up the person's own value.
    public var offersAutomatic: Bool { kind == .person }

    /// Its first words: "Automatic", "Set by you", "Shared".
    public var title: String {
        switch kind {
        case .automatic: String(localized: "Automatic")
        case .person: String(localized: "Set by you")
        case .shared: String(localized: "Shared with the repo")
        }
    }

    /// Title and detail in one line.
    public var text: String { detail.map { "\(title) · \($0)" } ?? title }

    /// Nil when the daemon doesn't say: an older one, or one that hasn't looked at the project yet.
    public static func name(of project: Project) -> Self? {
        guard let detected = project.detected else { return nil }
        guard let name = detected.name else { return Self(kind: .person, detail: nil) }
        guard let file = name.file, let key = name.key else { return Self(kind: .automatic, detail: String(localized: "From the folder’s name")) }
        return Self(kind: .automatic, detail: key.hasSuffix("CFBundleDisplayName")
            ? String(localized: "From the display name in \(file)") : String(localized: "From \(key) in \(file)"))
    }

    /// Nil as for the name. The order is the daemon's: the person's, the repo's shared one, the one found.
    public static func icon(of project: Project) -> Self? {
        guard let detected = project.detected else { return nil }
        let entry = (project.settings ?? ProjectSettings())[.icon]
        if entry.userApplied, entry.user != nil { return Self(kind: .person, detail: nil) }
        if entry.sharedApplied, entry.shared != nil { return Self(kind: .shared, detail: String(localized: "From .percolator.json")) }
        guard let icon = detected.icon else { return Self(kind: .automatic, detail: String(localized: "No icon found in the project")) }
        return Self(kind: .automatic, detail: String(localized: "From \(icon.path)"))
    }

    /// The settings row's two lines under a project's name; empty when the daemon doesn't say.
    public static func summary(of project: Project) -> [String] {
        [name(of: project).map { String(localized: "Name: \($0.text)") }, icon(of: project).map { String(localized: "Icon: \($0.text)") }].compactMap(\.self)
    }
}

extension DaemonStore {
    /// Gives up the person's own icon, never the repo's shared one.
    public func resetIcon(_ id: ProjectID) async throws {
        _ = try await updateProjectSetting(id, SettingWrite(key: .icon, user: .remove))
    }
}
