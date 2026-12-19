import Foundation
import PercolatorPanelsKit

let stdin = FileHandle.standardInput.readDataToEndOfFile()
let outcome = ScriptProgram.run(
    arguments: Array(CommandLine.arguments.dropFirst()), stdin: stdin, environment: ProcessInfo.processInfo.environment,
    directory: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true), commands: ProcessScriptCommands())
FileHandle.standardOutput.write(outcome.output)
FileHandle.standardError.write(outcome.error)
exit(outcome.status)
