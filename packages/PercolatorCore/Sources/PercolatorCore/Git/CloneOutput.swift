import Foundation
import PercolatorProtocol

/// Reads what `git clone --progress` writes to stderr (#1726), English under `LC_ALL=C`. Hostile text: `remote:` lines are
/// the server's, so they never count as progress, and one only ever says that a repository wasn't found.
enum CloneOutput {
    struct Progress: Equatable, Sendable {
        var phase: ProjectClone.Phase
        var percent: Int
    }

    /// Longest `message` of a failure, in characters.
    static let maxMessageLength = 500

    private static let meters: [(prefix: String, phase: ProjectClone.Phase)] = [
        ("Receiving objects:", .receiving), ("Resolving deltas:", .resolving), ("Updating files:", .checkingOut),
        ("Checking out files:", .checkingOut), ("Filtering content:", .checkingOut),
    ]

    /// The newest meter in `text` (the output's tail: its first line may be cut).
    static func progress(in text: String) -> Progress? {
        for line in lines(text).reversed() {
            guard let meter = meters.first(where: { line.hasPrefix($0.prefix) }) else { continue }
            let digits = line.dropFirst(meter.prefix.count).drop { $0 == " " }.prefix { $0.isASCII && $0.isNumber }
            guard digits.count <= 3, let percent = Int(digits), percent <= 100 else { continue }
            return Progress(phase: meter.phase, percent: percent)
        }
        return nil
    }

    /// Why a clone that exited with an error did.
    static func failure(in text: String) -> ProjectCloneFailure {
        let all = lines(text)
        let own = all.filter { line in
            !line.hasPrefix("remote:") && !line.hasPrefix("Cloning into") && !meters.contains { line.hasPrefix($0.prefix) }
        }
        let message = own.suffix(6).map { $0.hasPrefix("fatal: ") ? String($0.dropFirst(7)) : $0 }.joined(separator: "\n")
        return ProjectCloneFailure(kind: kind(own: own, all: all), message: message.isEmpty ? nil : String(message.prefix(maxMessageLength)))
    }

    private static func kind(own: [String], all: [String]) -> ProjectCloneFailure.Kind {
        func says(_ texts: String...) -> Bool { own.contains { line in texts.contains { line.localizedCaseInsensitiveContains($0) } } }
        if says("Host key verification failed", "REMOTE HOST IDENTIFICATION HAS CHANGED", "No matching host key") { return .hostKey }
        // ssh's own line: `git@host: Permission denied (publickey,password).`
        if says("Permission denied (", "Too many authentication failures") { return .sshKey }
        if all.contains(where: { $0.hasPrefix("remote:") && $0.localizedCaseInsensitiveContains("repository not found") }) { return .notFound }
        if says("terminal prompts disabled", "could not read Username", "could not read Password", "Authentication failed",
                // `credential.interactive=false`.
                "unable to get password from user", "The requested URL returned error: 401", "The requested URL returned error: 403") { return .signIn }
        if says("Repository not found", "does not appear to be a git repository", "The requested URL returned error: 404")
            || own.contains(where: { $0.hasPrefix("fatal: repository '") && ($0.hasSuffix("' not found") || $0.hasSuffix("' does not exist")) }) {
            return .notFound
        }
        if says("Could not resolve host", "Couldn't connect to server", "Failed to connect", "Connection refused", "Connection timed out",
                "Operation timed out", "Network is unreachable", "No route to host", "unable to look up", "unable to connect to",
                "Connection closed by", "Connection reset", "early EOF", "the remote end hung up unexpectedly") { return .network }
        return .other
    }

    /// Meters rewrite their line with `\r`. Control and invisible characters go: the text is shown.
    private static func lines(_ text: String) -> [String] {
        text.unicodeScalars.split { $0 == "\n" || $0 == "\r" }.map { line in
            var kept = String.UnicodeScalarView()
            kept.append(contentsOf: line.filter { !CharacterSet.controlCharacters.contains($0) && $0.properties.generalCategory != .format })
            return String(kept).trimmingCharacters(in: .whitespaces)
        }.filter { !$0.isEmpty }
    }
}
