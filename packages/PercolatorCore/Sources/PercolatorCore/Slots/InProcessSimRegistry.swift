import Foundation
import Slots
import SlotsClient

/// `xcslot sim … --json` in process (`SimAPI`) when no `xcslot` is bundled (`swift test`, `swift run percolatord`):
/// the same parse and documents as the CLI. Goes with Core's `Slots` dependency (#1062).
struct InProcessSimRegistry: SimulatorRegistry {
    let environment: @Sendable () async -> [String: String]

    func run(_ request: SimRegistryRequest, environment extra: [String: String]) async -> Data? {
        let environment = await environment().merging(extra) { $1 }
        return await BlockingIO.runToCompletion { Self.answer(["sim"] + request.arguments, environment: environment) }
    }

    /// Blocks (flocks, `simctl`).
    static func answer(_ arguments: [String], environment: [String: String]) -> Data? {
        guard let command = try? CLIParse.parse(arguments, environment: environment) else { return nil }
        let context = SimAPI.Context(environment: environment)
        let line: String?
        switch command {
        // Paths realpath'd as the CLI does (`SimAPI.canonical`).
        case .simList(true, var query, _):
            query.inside = query.inside.map(SimAPI.canonical)
            line = try? SlotsAPI.line(SimAPI.list(query, context: context))
        case .simEnsureJSON(let request, _):
            switch SimAPI.ensure(request, worktree: request.worktree.map(SimAPI.canonical) ?? "", context: context) {
            case .success(let ensured): line = try? SlotsAPI.line(ensured)
            case .failure(let error): line = try? SlotsAPI.line(error)
            }
        case .simDelete(let target, _):
            let target: SimAPI.DeleteTarget = if case .inside(let root) = target { .inside(SimAPI.canonical(root)) } else { target }
            line = try? SlotsAPI.line(SimAPI.delete(target, context: context))
        case .simExpire(let request, _):
            line = try? SimAPI.expire(request, context: context).map(SlotsAPI.line)
                ?? SlotsAPI.line(SlotsSimError(code: .failed, message: "xcrun simctl list failed"))
        case .simImport(let from, let inside, _):
            do {
                line = try SlotsAPI.line(try SimAPI.importing(from: URL(fileURLWithPath: from, isDirectory: true), inside: inside.map(SimAPI.canonical), context: context))
            } catch {
                line = try? SlotsAPI.line(SlotsSimError(code: .registry, message: "simulator registry unavailable (\(error.reason))"))
            }
        default:
            line = nil
        }
        return line.map { Data(($0 + "\n").utf8) }
    }
}
