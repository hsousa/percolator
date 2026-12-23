import Foundation
import Observation
import PercolatorProtocol

/// The Compare sheet of a customized panel (#1430): what changed in the bundled panel since it was copied, and Keep Mine,
/// which records that version as seen. One per opened sheet.
@MainActor @Observable
public final class PanelCompareModel: Identifiable {
    public enum Phase: Equatable, Sendable {
        case loading
        case loaded(PanelComparison)
        case failed(String)
    }

    public let panel: String
    public private(set) var phase: Phase = .loading
    /// Why Keep Mine was refused; the comparison is read again meanwhile.
    public private(set) var keepError: String?
    public private(set) var isKeeping = false
    @ObservationIgnored private let compare: @MainActor () async throws -> PanelComparison
    @ObservationIgnored private let keep: @MainActor (_ version: String) async throws -> Void

    public init(
        panel: String, compare: @escaping @MainActor () async throws -> PanelComparison,
        keep: @escaping @MainActor (_ version: String) async throws -> Void
    ) {
        self.panel = panel
        self.compare = compare
        self.keep = keep
    }

    public convenience init(store: DaemonStore, panel: String) {
        self.init(
            panel: panel, compare: { try await store.comparePanel(panel) },
            keep: { try await store.keepCustomizedPanel(panel, version: $0) })
    }

    public var comparison: PanelComparison? {
        if case .loaded(let comparison) = phase { return comparison }
        return nil
    }

    public func load() async {
        do {
            phase = .loaded(try await compare())
        } catch {
            phase = .failed(Self.message(error))
        }
    }

    /// Keeps the copy as it is, at the version shown; true once the daemon took it. Refused (the bundled panel changed
    /// again): the newer comparison shows under the reason.
    public func keepMine() async -> Bool {
        guard let version = comparison?.version, !isKeeping else { return false }
        isKeeping = true
        keepError = nil
        defer { isKeeping = false }
        do {
            try await keep(version)
            return true
        } catch {
            keepError = Self.message(error)
            await load()
            return false
        }
    }

    private static func message(_ error: any Error) -> String { (error as? ProtocolError)?.message ?? error.localizedDescription }
}
