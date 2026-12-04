import Foundation
import Testing

/// ADR 0016 (#794): one agent surface and transcript table are kept across agents. A per-agent `.id(…agentID)` rebuilds
/// what it sits on per agent, which for an AppKit host means the insert and key-view loop pass the kept surface exists
/// to avoid. So under PercolatorUI's `Agent/` such an `.id` sits only on the listed pure-SwiftUI leaves (throwaway state),
/// and none of their files holds a representable or a `Menu`/`Picker` (an AppKit pop-up button on macOS: the status bar's
/// three cost ~5 ms a switch under an `.id`, #794's perf run); `SurfaceBody`'s agent tab carries no `.id` at all.
/// The leaf is the view the modifier chain starts at: the nearest line at or left of the `.id` line's indentation that
/// opens with a type name (`Name(` / `Name {`), the `.id` line itself first. Scans the repo via `#filePath`.
// 3 minutes: a repo scan grows with the repo (71 s on the 3-core CI runner, #1234).
@Suite(.timeLimit(.minutes(3)), .offThePool) struct AgentSurfaceIdentityGuardTests {
    static let agentDirectory = "packages/PercolatorUI/Sources/PercolatorUI/Agent"
    static let surfaceBody = "apps/mac/Sources/Shell/SurfaceBody.swift"
    /// Leaves allowed a per-agent `.id`, by the start of the line their chain opens on.
    static let allowedLeaves = ["ProviderUnavailableBanner("]
    /// The types those leaves draw; their files must hold no AppKit-backed view.
    static let leafTypes = ["ProviderUnavailableBanner"]
    /// What makes an AppKit view on macOS.
    static let appKitBacked = ["Representable", "Menu {", "Picker("]
    /// Leaves allowed a pop-up anyway, with why: shown only while the agent's provider is unavailable, and its Check Again
    /// result and Switch confirmation are the agent's.
    static let popUpExceptions = ["ProviderUnavailableBanner": ["Menu {"]]

    struct Finding: Equatable {
        let line: Int
        let leaf: String
    }

    static func indentation(_ line: Substring) -> Int { line.prefix { $0 == " " }.count }

    /// The line a modifier chain at `index` starts on: a type name opening a call or a closure.
    static func leaf(of index: Int, in lines: [Substring]) -> Substring? {
        let limit = indentation(lines[index])
        for candidate in stride(from: index, through: 0, by: -1) {
            let line = lines[candidate]
            let trimmed = line.drop { $0 == " " }
            guard !trimmed.isEmpty, candidate == index || indentation(line) <= limit else { continue }
            guard let first = trimmed.first, first.isUppercase else { continue }
            let name = trimmed.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
            let rest = trimmed.dropFirst(name.count)
            if rest.hasPrefix("(") || rest.hasPrefix(" {") { return trimmed }
        }
        return nil
    }

    /// Every per-agent `.id` whose chain starts at a leaf not in `allowedLeaves` (1-based lines).
    static func scan(_ source: String) -> [Finding] {
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        var findings: [Finding] = []
        for (index, line) in lines.enumerated() where line.contains(".id(") {
            guard let range = line.range(of: ".id("), line[range.upperBound...].prefix(while: { $0 != ")" }).contains("agentID") else {
                continue
            }
            let leaf = Self.leaf(of: index, in: lines).map(String.init) ?? ""
            if !allowedLeaves.contains(where: { leaf.hasPrefix($0) }) { findings.append(Finding(line: index + 1, leaf: leaf)) }
        }
        return findings
    }

    /// `SurfaceBody`'s `.agent` case and `AgentTab` carry no `.id(`.
    static func surfaceBodyIDs(_ source: String) -> [String] {
        var found: [String] = []
        if let start = source.range(of: "case .agent(") {
            let rest = source[start.upperBound...]
            let end = rest.range(of: "case .")?.lowerBound ?? rest.endIndex
            if rest[..<end].contains(".id(") { found.append("case .agent") }
        }
        if let start = source.range(of: "struct AgentTab: View {") {
            let rest = source[start.upperBound...]
            let end = rest.range(of: "\n}\n")?.lowerBound ?? rest.endIndex
            if rest[..<end].contains(".id(") { found.append("AgentTab") }
        }
        return found
    }

    static func read(_ path: String) throws -> String {
        try String(contentsOf: AgentsDocSizeGuardTests.repoRoot.appending(path: path), encoding: .utf8)
    }

    static func agentSources() -> [URL] {
        let root = AgentsDocSizeGuardTests.repoRoot.appending(path: agentDirectory)
        let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
        return (walker?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" }
    }

    @Test func perAgentIDsSitOnlyOnTheListedLeaves() throws {
        let sources = Self.agentSources()
        #expect(!sources.isEmpty)
        var findings: [String] = []
        var seen = 0
        for url in sources {
            let source = try String(contentsOf: url, encoding: .utf8)
            seen += source.components(separatedBy: ".id(session.agentID)").count - 1
            findings += Self.scan(source).map { "\(url.lastPathComponent):\($0.line) on `\($0.leaf)`" }
        }
        #expect(findings.isEmpty, "a per-agent .id above an AppKit host (ADR 0016): \(findings)")
        #expect(seen == Self.allowedLeaves.count, "each listed leaf keeps its .id: drop a leaf from the list with its .id")
    }

    @Test func theListedLeavesHoldNoAppKitView() throws {
        for type in Self.leafTypes {
            let files = try Self.agentSources().filter { try String(contentsOf: $0, encoding: .utf8).contains("struct \(type): View") }
            #expect(files.count == 1, "\(type) is defined once under Agent/")
            for file in files {
                let source = try String(contentsOf: file, encoding: .utf8)
                let found = Self.appKitBacked.filter { source.contains($0) && !(Self.popUpExceptions[type] ?? []).contains($0) }
                #expect(found.isEmpty, "\(type) holds an AppKit view (\(found)): keep it, its state in `AgentSurfaceState`")
            }
        }
    }

    @Test func theAgentTabCarriesNoIdentity() throws {
        #expect(Self.surfaceBodyIDs(try Self.read(Self.surfaceBody)).isEmpty)
    }

    // MARK: The scanner itself

    @Test func anIDOnAnotherViewIsFound() {
        let source = """
            VStack {
                AgentTranscriptSection(session: session)
                    .padding()
                    .id(session.agentID)
                ProviderUnavailableBanner(input: input)
                    .contentColumn()
                    .id(session.agentID)
                StatusBar(input: input).id(session.agentID)
            }
            """
        #expect(Self.scan(source) == [
            Finding(line: 4, leaf: "AgentTranscriptSection(session: session)"),
            Finding(line: 8, leaf: "StatusBar(input: input).id(session.agentID)"),
        ])
    }

    @Test func anIDOnAMultiLineLeafOrOnTheSameLineIsAllowed() {
        let source = """
            ProviderUnavailableBanner(
                block: block
            )
            .id(session.agentID)
            ProviderUnavailableBanner(block: block).id(session.agentID)
            Text("x").id(row.id)
            """
        #expect(Self.scan(source).isEmpty)
    }

    @Test func anIDInTheAgentCaseOrTheTabIsFound() {
        let tagged = """
            case .agent(let id)?:
                AgentTab(agentID: id).id(id)
            case .diff?:
            """
        #expect(Self.surfaceBodyIDs(tagged) == ["case .agent"])
        let tab = "struct AgentTab: View {\n    var body: some View { Host().id(agentID) }\n}\n"
        #expect(Self.surfaceBodyIDs(tab) == ["AgentTab"])
    }
}
