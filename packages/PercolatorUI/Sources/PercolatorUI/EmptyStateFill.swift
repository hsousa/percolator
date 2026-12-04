import SwiftUI

public extension View {
    /// Every `ContentUnavailableView` ends its chain with this (`EmptyStateFillGuardTests`): SwiftUI sizes one to its
    /// content, so beside a bar or header the pair floats mid-tab or sinks to its foot instead of the bar staying on top.
    func emptyStateFill() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
