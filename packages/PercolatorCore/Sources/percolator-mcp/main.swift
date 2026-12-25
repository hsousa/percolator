import Foundation
import PercolatorMCPKit

// percolator-mcp (#258): the MCP server (stdio) an agent runs to reach its session's browser tabs and simulators through percolatord.
// Env: PERCOLATOR_MCP_SOCKET, PERCOLATOR_MCP_TOKEN, PERCOLATOR_MCP_SESSION (see PercolatorMCPKit/AGENTS.md).
// stdout carries only JSON-RPC; diagnostics go to stderr. Ends at EOF on stdin.

// A client that hung up must not kill the process mid-write with SIGPIPE: the write fails and the next read sees EOF.
signal(SIGPIPE, SIG_IGN)

let environment = ProcessInfo.processInfo.environment
let context = MCPLaunch.context(environment: environment) { message in
    FileHandle.standardError.write(Data("percolator-mcp: \(message)\n".utf8))
}
let output = StdioLineWriter(handle: .standardOutput)
let server = MCPServer(registry: MCPLaunch.registry, context: context, landing: environment[MCPLaunch.landingVariable])
await server.run(input: StdioLineWriter.lines(from: .standardInput)) { line in
    await output.write(line)
}
