import Foundation
import PercolatorClient
import PercolatorProtocol

/// What a clone says while it runs and when it failed (#1726). Pure; THE wording for Add Project and for an agent's request.
public enum CloneText {
    /// `owner/repo`, or the address where there is no shorter name.
    public static func title(_ clone: ProjectClone) -> String { (try? CloneSource(parsing: clone.url))?.title ?? clone.url }

    /// "Receiving objects · 42%".
    static func progress(_ clone: ProjectClone) -> String {
        let phase = switch clone.phase {
        case .connecting, .unknown: paletteText("Connecting…")
        case .receiving: paletteText("Receiving objects")
        case .resolving: paletteText("Resolving changes")
        case .checkingOut: paletteText("Checking out files")
        case .adding, .finished, .failed: paletteText("Adding the project…")
        }
        return clone.percent.map { "\(phase) · \($0)%" } ?? phase
    }

    /// The whole clone, 0...1: git counts each phase from 0 again, and receiving is most of the wait. Nil until git counts.
    static func fraction(_ clone: ProjectClone) -> Double? {
        let share = Double(clone.percent ?? 0) / 100
        return switch clone.phase {
        case .connecting, .unknown: nil
        case .receiving: share * 0.8
        case .resolving: 0.8 + share * 0.1
        case .checkingOut: 0.9 + share * 0.1
        case .adding, .finished, .failed: 1
        }
    }

    /// Where the project turns up once the form is closed.
    static func closing(space: String?) -> String {
        space.map { paletteText("You can close this. The project appears in \($0) when it’s done.") }
            ?? paletteText("You can close this. The project appears in the sidebar when it’s done.")
    }

    /// Under the address field: an example, what is wrong, or what will be cloned.
    static func hint(address: String, source: Result<CloneSource, CloneSource.Refusal>) -> (text: String, isProblem: Bool) {
        if address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return (paletteText("For example acme/widgets or git@example.com:team/app.git"), false)
        }
        return switch source {
        case .success(let source): (source.url, false)
        case .failure(.notAnAddress): (paletteText("Not a git URL or owner/repo yet"), false)
        case .failure(.password): (paletteText("Percolator never takes a password. Remove it from the address."), true)
        }
    }

    /// Who signs in. `isLocal`: the host is This Mac.
    static func signInNote(hostName: String, isLocal: Bool) -> String {
        isLocal
            ? paletteText("Uses this Mac’s git sign-in and SSH keys. Percolator never asks for a password.")
            : paletteText("Clones on \(hostName), with its git sign-in and SSH keys. Percolator never asks for a password.")
    }

    public struct Failure: Equatable, Sendable {
        /// "Couldn’t clone acme/widgets".
        public let title: String
        /// Why, and what to do about it.
        public let explanation: String
        /// What to run on the host first, in order.
        public let commands: [String]
        /// git's own words, where they say more.
        public let detail: String?
        /// Whether anything stays on the host.
        public let leftover: String

        let hasLeftover: Bool

        /// Without the commands: an alert has no room to copy them from.
        public var summary: String { "\(title). \(explanation)" + (hasLeftover ? " \(leftover)" : "") }
    }

    public static func failure(_ clone: ProjectClone, hostName: String, isLocal: Bool) -> Failure {
        let mac = isLocal ? paletteText("this Mac") : hostName
        // Starts a sentence; a host's name is never recased.
        let theMac = isLocal ? paletteText("This Mac") : hostName
        let source = try? CloneSource(parsing: clone.url)
        let server = source.map { $0.host == RemoteKey.defaultHost ? "GitHub" : $0.host } ?? paletteText("The server")
        let isGitHub = source?.host == RemoteKey.defaultHost
        let kind = clone.failure?.kind ?? .other
        var commands: [String] = []
        let explanation: String
        switch kind {
        case .signIn where isGitHub:
            explanation = paletteText("GitHub didn’t accept a sign-in from \(mac), or the repository doesn’t exist. Run these on \(mac), then try again:")
            commands = ["gh auth login", "gh auth setup-git"]
        case .signIn:
            explanation = paletteText(
                "\(server) didn’t accept a sign-in from \(mac), or there is no such repository. Add an SSH key of \(mac) to your account and clone the SSH address, or set up a credential helper.")
        case .sshKey:
            explanation = paletteText("\(server) didn’t accept an SSH key of \(mac). Add one to your account there, check it on \(mac), then try again:")
            commands = sshCommand(source).map { [$0] } ?? []
        case .hostKey:
            explanation = paletteText("\(theMac) doesn’t trust \(server)’s SSH key yet, or the key changed. Connect once on \(mac) and check the key it shows, then try again:")
            commands = sshCommand(source).map { [$0] } ?? []
        case .notFound: explanation = paletteText("There is no such repository on \(server), or the account on \(mac) can’t see it.")
        case .network: explanation = paletteText("\(theMac) couldn’t reach \(server). Check its connection, then try again.")
        case .stalled: explanation = paletteText("\(server) stopped answering. Try again later.")
        case .interrupted: explanation = paletteText("Percolator restarted on \(mac) before it was done.")
        case .other: explanation = paletteText("git stopped with an error.")
        }
        return Failure(
            title: paletteText("Couldn’t clone \(title(clone))"), explanation: explanation, commands: commands,
            detail: kind == .other || kind == .notFound || kind == .network ? clone.failure?.message : nil,
            leftover: clone.failure?.leftFiles == true
                ? paletteText("Some of its files may still be in \(clone.path).") : paletteText("Nothing was left behind."),
            hasLeftover: clone.failure?.leftFiles == true)
    }

    /// Made only of what `CloneSource` read: it is there to be pasted into a shell.
    private static func sshCommand(_ source: CloneSource?) -> String? {
        guard let source else { return nil }
        if let parts = URLComponents(string: source.url), parts.scheme == "ssh" {
            return "ssh -T \(parts.port.map { "-p \($0) " } ?? "")\(parts.user.map { "\($0)@" } ?? "")\(source.host)"
        }
        guard !source.url.contains("://"), let address = source.url.split(separator: ":").first else { return nil }
        return "ssh -T \(address)"
    }
}
