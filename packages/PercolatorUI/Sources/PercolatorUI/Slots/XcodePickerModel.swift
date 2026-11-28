import Foundation
import PercolatorProtocol

/// The Xcode picker of a project's settings and a session's menu (ADR 0031, #1067): Default (project) or Inherit
/// (session), then the host's installed Xcodes, newest first. A stored choice no installed Xcode matches stays listed,
/// marked, and selected.
public struct XcodePickerModel: Equatable, Sendable {
    public enum Scope: Equatable, Sendable {
        case project
        /// `projectChoice`: what the session inherits.
        case session(projectChoice: String?)
    }

    public struct Option: Identifiable, Equatable, Sendable {
        /// What `project.setXcode`/`session.setXcode` stores; nil = Default/Inherit.
        public let choice: String?
        public let title: String
        /// False for a stored choice no installed Xcode matches.
        public let installed: Bool
        public var id: String { choice ?? "" }
    }

    public static let notice = String(localized: "Applies to new terminals and agents.", bundle: #bundle)
    public static let noneInstalled = String(localized: "No Xcode found on this host.", bundle: #bundle)

    public let options: [Option]
    /// The option shown selected: the stored choice, or the installed Xcode it resolves to.
    public let selection: String?
    /// The host's list is known and empty.
    public var showsNoneInstalled: Bool { installedCount == 0 }
    private let installedCount: Int?

    /// `installed` nil = not known yet (an older daemon, a failed read): the stored choice shows without a verdict.
    public init(installed: [XcodeInstall]?, choice: String?, scope: Scope) {
        let installs = Self.distinct(installed ?? [])
        installedCount = installed.map { _ in installs.count }
        var options = [Option(choice: nil, title: Self.inheritTitle(scope, installs: installs), installed: true)]
        options += installs.map { install in
            Option(choice: Self.choice(for: install, in: installs), title: Self.title(install, in: installs), installed: true)
        }
        let match = choice.flatMap { Self.install(matching: $0, in: installs) }
        if let choice, match == nil {
            let title = installed == nil
                ? choice : String(localized: "\(choice) (not installed)", bundle: #bundle)
            options.append(Option(choice: choice, title: title, installed: installed == nil))
            selection = choice
        } else {
            selection = match.map { Self.choice(for: $0, in: installs) }
        }
        self.options = options
    }

    /// What can be chosen: an Xcode whose build was read, once per build (the selected copy, else the first).
    public static func distinct(_ installs: [XcodeInstall]) -> [XcodeInstall] {
        installs.filter { install in
            !install.build.isEmpty
                && (install.selected || !installs.contains { $0.build == install.build && $0.selected })
        }.reduce(into: [XcodeInstall]()) { kept, install in
            if !kept.contains(where: { $0.build == install.build }) { kept.append(install) }
        }
    }

    /// The version, or the build when another installed Xcode has the same version.
    public static func choice(for install: XcodeInstall, in installs: [XcodeInstall]) -> String {
        installs.contains { $0.version == install.version && $0.build != install.build } ? install.build : install.version
    }

    /// xcslot's matching (ADR 0031): the build, else the exact version (a release before a beta), else a major alone =
    /// its newest release.
    public static func install(matching choice: String, in installs: [XcodeInstall]) -> XcodeInstall? {
        if let found = installs.first(where: { $0.build == choice }) { return found }
        let exact = installs.filter { $0.version == choice }
        if let found = exact.first(where: { !$0.beta }) ?? exact.first { return found }
        guard !choice.isEmpty, choice.allSatisfy(\.isNumber) else { return nil }
        return installs.filter { !$0.beta && ($0.version == choice || $0.version.hasPrefix(choice + ".")) }
            .max { $0.version.compare($1.version, options: .numeric) == .orderedAscending }
    }

    public static func title(_ install: XcodeInstall, in installs: [XcodeInstall] = []) -> String {
        var title = install.beta
            ? install.betaNumber.map { String(localized: "Xcode \(install.version) beta \($0)", bundle: #bundle) }
                ?? String(localized: "Xcode \(install.version) beta", bundle: #bundle)
            : String(localized: "Xcode \(install.version)", bundle: #bundle)
        if installs.contains(where: { $0.version == install.version && $0.build != install.build }) {
            title += " (\(install.build))"
        }
        return title
    }

    private static func inheritTitle(_ scope: Scope, installs: [XcodeInstall]) -> String {
        switch scope {
        case .project:
            guard let selected = installs.first(where: \.selected) else { return String(localized: "Default", bundle: #bundle) }
            return String(localized: "Default (\(title(selected, in: installs)))", bundle: #bundle)
        case .session(let projectChoice):
            guard let projectChoice else {
                return String(localized: "Inherit (Default)", bundle: #bundle)
            }
            let name = install(matching: projectChoice, in: installs).map { title($0, in: installs) } ?? projectChoice
            return String(localized: "Inherit (\(name))", bundle: #bundle)
        }
    }
}
