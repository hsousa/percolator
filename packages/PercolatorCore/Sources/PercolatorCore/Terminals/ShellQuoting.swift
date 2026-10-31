import Foundation

/// POSIX shell quoting for display (`TerminalProgram.displayCommand`): nothing Percolator runs goes through a shell
/// command line built from config.
enum ShellQuoting {
    /// `word` in single quotes for a POSIX shell (an embedded `'` becomes `'\''`).
    static func quote(_ word: String) -> String {
        "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
