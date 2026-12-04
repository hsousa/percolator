import Foundation

/// Decides the `accessibility` capability and reads one device's frontmost app (`AXTranslatorProvider` live).
public protocol AccessibilityProvider: Sendable {
    func isAccessibilityAvailable(_ frameworks: LoadedFrameworks?) -> Bool
    /// The frontmost app's tree, frames mapped to the displayed space of `orientation` (the device orientation the
    /// worker tracks); `contentFollows` = the orientation is the content's own (frames already displayed, #1255).
    /// Bounded in time (`.timedOut`), cancellable (`.cancelled`).
    func frontmostTree(udid: String, developerDir: String, orientation: DeviceOrientation, contentFollows: Bool)
        async throws(UITreeError) -> UITreeSnapshot
}

extension WorkerOpTable {
    static let accessibilityUnavailableReason =
        "AccessibilityPlatformTranslation or the CoreSimulator accessibility bridge is missing on this Mac"

    /// Registers `uiTree {}` → `{width, height, elements}` (`UITreeSnapshot.result`), the `accessibility` probe and
    /// `reason.accessibility` when it fails. Frames follow the orientation tracked by `withHID` (shared cell).
    public func withAccessibility(_ provider: some AccessibilityProvider) -> WorkerOpTable {
        let loader = self.loader, developerDir = self.developerDir, orientation = self.orientation
        let fold = self.fold
        return registering("uiTree") { request in
            guard provider.isAccessibilityAvailable(loader()) else { return .failure(request.id, "accessibility unavailable") }
            do throws(UITreeError) {
                let space = fold.treeSpace(tracked: orientation.value)
                let tree = try await provider.frontmostTree(udid: request.udid, developerDir: developerDir.value,
                                                            orientation: space.orientation,
                                                            contentFollows: space.contentFollows)
                return .success(request.id, tree.result)
            } catch {
                return .failure(request.id, error.description)
            }
        }
        .probing(CapabilityProbe(name: "accessibility") { provider.isAccessibilityAvailable($0) })
        .hooking(prepare: {}, reasons: {
            provider.isAccessibilityAvailable(loader()) ? [:] : ["reason.accessibility": Self.accessibilityUnavailableReason]
        })
    }
}
