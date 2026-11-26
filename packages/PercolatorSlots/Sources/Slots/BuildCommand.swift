import Foundation

/// The build tool a command runs: argv[0] itself, or the tool `xcrun` runs for it (#1010). Everything that reads a
/// run's command (queue decision, `-jobs`, device lease, simulator isolation, build folder, label) goes through this.
public struct BuildCommand: Equatable, Sendable {
    /// `xcodebuild` or `swift`, never `xcrun`.
    public var tool: ShimTool
    /// The tool's index in the command.
    public var index: Int
    /// The tool's own arguments (never `xcrun`'s).
    public var arguments: [String]

    /// nil = runs no build tool.
    public static func parse(_ command: [String]) -> BuildCommand? {
        guard let first = command.first else { return nil }
        switch tool(first) {
        case .xcrun?:
            guard let index = xcrunToolIndex(command), let tool = tool(command[index]), tool != .xcrun else { return nil }
            return BuildCommand(tool: tool, index: index, arguments: Array(command[(index + 1)...]))
        case let tool?: return BuildCommand(tool: tool, index: 0, arguments: Array(command.dropFirst()))
        case nil: return nil
        }
    }

    private static func tool(_ path: String) -> ShimTool? { ShimTool(rawValue: URL(fileURLWithPath: path).lastPathComponent) }

    /// `xcrun` options taking the next argument (it accepts no `--sdk=…` form).
    static let xcrunValueOptions = ["--sdk", "-sdk", "--toolchain", "-toolchain"]
    /// `xcrun` options that print something instead of running the tool (as are all `--show-…`).
    static let xcrunQueryOptions = ["-f", "--find", "-find", "-h", "--help", "-help", "--version", "-version"]

    /// Where the tool `xcrun` runs sits in `command`; nil when it runs none. `ShimScript`'s `xcrun` script repeats
    /// these rules in `sh`.
    private static func xcrunToolIndex(_ command: [String]) -> Int? {
        var index = 1
        while index < command.count {
            let argument = command[index]
            if xcrunValueOptions.contains(argument) {
                index += 2
            } else if xcrunQueryOptions.contains(argument) || argument.hasPrefix("--show-") || argument.hasPrefix("-show-") {
                return nil
            } else if argument.hasPrefix("-") {
                index += 1
            } else {
                return index
            }
        }
        return nil
    }
}
