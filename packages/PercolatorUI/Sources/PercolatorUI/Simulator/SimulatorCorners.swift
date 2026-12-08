import PercolatorProtocol
import SwiftUI

extension SimulatorCornerRadii {
    static func uniform(_ radius: Double) -> Self {
        Self(topLeft: radius, topRight: radius, bottomLeft: radius, bottomRight: radius)
    }

    func map(_ transform: (Double) -> Double) -> Self {
        Self(topLeft: transform(topLeft), topRight: transform(topRight),
             bottomLeft: transform(bottomLeft), bottomRight: transform(bottomRight))
    }

    /// After turning the screen `turns` quarter turns clockwise.
    func turned(_ turns: Int) -> Self {
        (0..<((turns % 4 + 4) % 4)).reduce(self) { corners, _ in
            Self(topLeft: corners.bottomLeft, topRight: corners.topLeft,
                 bottomLeft: corners.bottomRight, bottomRight: corners.topRight)
        }
    }
}

/// A continuous rounded rectangle with the device's own corners: physical left and right, never mirrored for
/// right-to-left layouts.
struct SimulatorScreenShape: InsettableShape {
    let corners: SimulatorCornerRadii
    var inset: CGFloat = 0

    var layoutDirectionBehavior: LayoutDirectionBehavior { .fixed }

    func path(in rect: CGRect) -> Path {
        let radii = corners.map { max($0 - Double(inset), 0) }
        return UnevenRoundedRectangle(
            topLeadingRadius: radii.topLeft, bottomLeadingRadius: radii.bottomLeft,
            bottomTrailingRadius: radii.bottomRight, topTrailingRadius: radii.topRight, style: .continuous
        ).path(in: rect.insetBy(dx: inset, dy: inset))
    }

    func inset(by amount: CGFloat) -> Self { Self(corners: corners, inset: inset + amount) }
}
