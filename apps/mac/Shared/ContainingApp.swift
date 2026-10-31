import Foundation

/// The app a helper is embedded in (`<App>.app/Contents/Helpers/<Helper>.app` → `<App>.app`), so the menu bar helper
/// always opens the copy it ships in, never another one Launch Services prefers. Nil for a helper run outside an app.
enum ContainingApp {
    static func url(ofHelper bundle: URL) -> URL? {
        let helpers = bundle.standardizedFileURL.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let app = contents.deletingLastPathComponent()
        guard helpers.lastPathComponent == "Helpers", contents.lastPathComponent == "Contents", app.pathExtension == "app" else {
            return nil
        }
        return app
    }
}
