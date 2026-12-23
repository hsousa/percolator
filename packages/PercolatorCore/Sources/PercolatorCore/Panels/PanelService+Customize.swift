import Foundation
import PercolatorProtocol

/// Customize, Compare, Keep Mine and Reset to Bundled (#1430): `PanelCustomizer` off the actor, then the open tabs of the
/// panel run again at once (the panels folder may not have been there to watch).
extension PanelService {
    /// `panel.customize`: the host's new copy, as `panel.catalog` lists it.
    func customize(_ panel: String) async throws -> PanelInfo {
        try await customizing { customizer throws(ProtocolError) in try customizer.customize(panel) }
        await rerun(panel: panel)
        guard let copy = try await catalog(nil).first(where: { $0.name == panel }) else { throw Self.notFound(panel) }
        return copy
    }

    func compare(_ panel: String) async throws -> PanelComparison {
        try await customizing { customizer throws(ProtocolError) in try customizer.compare(panel) }
    }

    func keepCustomized(_ params: PanelKeepCustomizedParams) async throws {
        try await customizing { customizer throws(ProtocolError) in try customizer.keep(params.panel, version: params.version) }
        // Nothing the panel runs changed: only what its tabs offer.
        await updateCustomization(of: params.panel, from: .outdated, to: .customized)
    }

    func resetToBundled(_ panel: String) async throws {
        try await customizing { customizer throws(ProtocolError) in try customizer.reset(panel) }
        await rerun(panel: panel)
    }

    /// Run to the end even for a caller that went: a copy and its origin belong together.
    private func customizing<T: Sendable>(_ work: @escaping @Sendable (PanelCustomizer) throws(ProtocolError) -> T) async throws -> T {
        let customizer = customizer
        return try await BlockingIO.runToCompletion { () -> Result<T, ProtocolError> in
            Result { () throws(ProtocolError) in try work(customizer) }
        }.get()
    }
}
