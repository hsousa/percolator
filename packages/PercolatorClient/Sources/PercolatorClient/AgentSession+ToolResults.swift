import Foundation
import PercolatorProtocol

/// The left-out tool results an `AgentSession` is fetching (#1704).
struct ToolResultLoads {
    private(set) var loading: Set<String> = []
    /// Bumped by every snapshot: an older fetch's end says nothing about the new window's markers.
    private(set) var generation = 0

    mutating func begin(_ ids: some Sequence<String>) { loading.formUnion(ids) }

    mutating func end(_ ids: some Sequence<String>, of generation: Int) {
        if generation == self.generation { loading.subtract(ids) }
    }

    mutating func restart() {
        generation += 1
        loading = []
    }
}

extension AgentSession {
    /// Fetches those of `ids` whose results the window left out (`ToolResult.leftOut`) and puts them in the conversation.
    /// An id being fetched is skipped, and so is one whose fetch failed unless `retrying`. One that can't be had is
    /// marked (`ToolResult.loadProblem`); a snapshot's fresh markers may be asked for again. Publishes nothing before it
    /// returns (a transcript calls it while it updates), but for a retry. Nil: nothing to fetch.
    @discardableResult
    public func loadToolResults(_ ids: some Sequence<String>, retrying: Bool = false) -> Task<Void, Never>? {
        let held = heldResults
        let wanted = ids.filter { id in
            guard let result = held[id], result.leftOut == true, !resultLoads.loading.contains(id) else { return false }
            return result.loadProblem == nil || (retrying && result.loadProblem == .failed)
        }
        guard !wanted.isEmpty else { return nil }
        if retrying { mark(wanted, nil) }
        let generation = resultLoads.generation
        resultLoads.begin(wanted)
        return Task { await fetchResults(wanted, generation: generation) }
    }

    private func fetchResults(_ ids: [String], generation: Int) async {
        defer { resultLoads.end(ids, of: generation) }
        var asked = ids
        do {
            while !asked.isEmpty {
                guard let source = provider() else { throw ClientError.connectionClosed }
                let answer = try await source.toolResults(agent: agentID, ids: asked)
                let answered = Set(answer.results.map(\.toolUseID)), remaining = Set(answer.remaining)
                let left = asked.filter { remaining.contains($0) && !answered.contains($0) }
                guard left.count < asked.count else { throw ClientError.unexpectedResponse }
                replaceResults(answer.results.filter { heldResults[$0.toolUseID]?.leftOut == true })
                if generation == resultLoads.generation {
                    mark(asked.filter { !answered.contains($0) && !remaining.contains($0) }, .gone)
                }
                asked = left
            }
        } catch {
            if generation == resultLoads.generation { mark(asked, .failed) }
        }
    }

    private func mark(_ ids: [String], _ problem: ToolResult.LoadProblem?) {
        replaceResults(ids.compactMap { id in
            guard var result = heldResults[id], result.leftOut == true, result.loadProblem != problem else { return nil }
            result.loadProblem = problem
            return result
        })
    }
}
