import Foundation

/// `percolator-panels <script.js>` (ADR 0053): reads the script, runs it with the panel's stdin, prints its tree. The
/// path is inside the panel's folder (`PERCOLATOR_PANEL_DIR`, else the working directory) and never leaves it: a
/// project panel's approval covers only its folder. The cache folder is `PERCOLATOR_PANEL_CACHE`.
public enum ScriptProgram {
    /// Exit status of a wrong command line (sysexits' `EX_USAGE`).
    public static let usageStatus: Int32 = 64
    /// Exit status of a script that can't be read (sysexits' `EX_NOINPUT`).
    public static let unreadableStatus: Int32 = 66

    public static func run(
        arguments: [String], stdin: Data, environment: [String: String], directory: URL, commands: any ScriptCommands
    ) -> PanelScript.Outcome {
        guard arguments.count == 1, let path = arguments.first, !path.isEmpty else {
            return PanelScript.Outcome(output: Data(), error: Data("usage: percolator-panels <script.js>\n".utf8), status: usageStatus)
        }
        let base = environment["PERCOLATOR_PANEL_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) } ?? directory
        guard let relative = inside(path) else {
            return PanelScript.Outcome(
                output: Data(), error: Data("\(path) isn't inside the panel's folder: name a script there, like panel.js\n".utf8), status: usageStatus)
        }
        let script = base.appending(path: relative, directoryHint: .notDirectory)
        guard let data = try? Data(contentsOf: script), let source = String(data: data, encoding: .utf8) else {
            return PanelScript.Outcome(output: Data(), error: Data("Couldn't read \(script.path)\n".utf8), status: unreadableStatus)
        }
        let cache = environment["PERCOLATOR_PANEL_CACHE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return PanelScript.run(source: source, name: script.path, stdin: stdin, cache: cache, commands: commands)
    }

    /// `path` with `.` and `..` resolved lexically (never through the file system), nil when it is absolute, empty or
    /// leaves the folder. A symlink inside the folder is part of the folder's hash, so following it is the folder's call.
    static func inside(_ path: String) -> String? {
        guard !path.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for part in path.split(separator: "/") where part != "." {
            if part == ".." {
                guard parts.popLast() != nil else { return nil }
            } else {
                parts.append(part)
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }
}
