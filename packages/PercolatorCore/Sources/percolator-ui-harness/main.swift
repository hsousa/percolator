import Foundation
import PercolatorUIHarnessKit

// The iOS UI-test lane's Mac-side fixture server (#431): `HarnessCommand`; `demo` boots the website's demo scene
// (#1182): `DemoCommand`.
do {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.first == "demo" {
        let command = try DemoCommand(arguments: Array(arguments.dropFirst()))
        try await command.run { await HarnessCommand.waitForTermination() }
    } else {
        let command = try HarnessCommand(arguments: arguments)
        try await command.run { await HarnessCommand.waitForTermination() }
    }
} catch {
    FileHandle.standardError.write(Data("percolator-ui-harness: \(error)\n".utf8))
    exit(1)
}
