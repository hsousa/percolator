import Foundation
import PercolatorUIHarnessKit

// The iOS UI-test lane's Mac-side fixture server (#431): `HarnessCommand`.
do {
    let command = try HarnessCommand(arguments: Array(CommandLine.arguments.dropFirst()))
    try await command.run { await HarnessCommand.waitForTermination() }
} catch {
    FileHandle.standardError.write(Data("percolator-ui-harness: \(error)\n".utf8))
    exit(1)
}
