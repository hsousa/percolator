import Foundation
import Testing

/// The apps are English only and ship no string catalog (#591): an Xcode IDE build syncs every extracted string into any
/// `.xcstrings` a target holds, leaving a dirty tree. Command-line builds don't, so only this catches one. Scans the repo
/// via `#filePath`.
@Suite(.timeLimit(.minutes(3)), .offThePool) struct StringCatalogGuardTests {
    @Test func noTargetHoldsAStringCatalog() {
        let apps = AgentsDocSizeGuardTests.repoRoot.appending(path: "apps")
        let walker = FileManager.default.enumerator(at: apps, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
        let files = walker?.allObjects as? [URL] ?? []
        #expect(files.contains { $0.pathExtension == "swift" })
        let catalogs = files.filter { $0.pathExtension == "xcstrings" }.map(\.lastPathComponent)
        #expect(catalogs.isEmpty, "an Xcode IDE build rewrites a string catalog; delete it: \(catalogs)")
    }
}
