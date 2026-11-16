import PercolatorProtocol
import SwiftUI

/// Counts body runs of the views that report to it (#634): hosted tests pin which bodies a store change re-runs. Nil
/// (nothing counted) outside those tests.
@MainActor final class BodyProbe {
    enum Body: Hashable {
        case workspace, surfaceBody, agentSurface
        case tabStrip(LayoutRegion)
    }

    private var counts: [Body: Int] = [:]

    func count(_ body: Body) -> Int { counts[body] ?? 0 }

    func hit(_ body: Body) { counts[body, default: 0] += 1 }
}

extension EnvironmentValues {
    @Entry var bodyProbe: BodyProbe?
}
