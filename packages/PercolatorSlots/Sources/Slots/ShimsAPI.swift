import Foundation
import SlotsClient

/// `xcslot shims install|uninstall|status --json` (ADR 0030): `ShimInstaller`'s outcomes as `api: 1` documents.
public enum ShimsAPI {
    public static func install(into directory: URL, xcslot: String, defaults: [String: String] = [:]) -> Result<SlotsShims, SlotsQueueError> {
        do {
            let outcomes = try ShimInstaller.install(into: directory, xcslot: xcslot, defaults: defaults)
            return .success(SlotsShims(directory: directory.path, shims: outcomes.map { outcome in
                SlotsShims.Shim(
                    tool: outcome.name, path: outcome.path,
                    change: outcome.change == .written ? SlotsShims.Shim.written : SlotsShims.Shim.unchanged)
            }))
        } catch ShimInstallError.foreignFile(let path) {
            return .failure(SlotsQueueError(code: .foreignFile, message: foreignFileMessage(path)))
        } catch {
            return .failure(SlotsQueueError(
                code: .failed, message: "cannot install shims into \(directory.path): \(error.localizedDescription)"))
        }
    }

    public static func uninstall(from directory: URL) -> Result<SlotsShimsRemoved, SlotsQueueError> {
        do {
            return .success(SlotsShimsRemoved(directory: directory.path, removed: try ShimInstaller.uninstall(from: directory)))
        } catch {
            return .failure(SlotsQueueError(
                code: .failed, message: "cannot remove shims from \(directory.path): \(error.localizedDescription)"))
        }
    }

    public static func status(of directory: URL) -> SlotsShimsStatus {
        SlotsShimsStatus(directory: directory.path, installed: ShimInstaller.isInstalled(in: directory))
    }

    public static func foreignFileMessage(_ path: String) -> String {
        "\(path) exists and is not an xcslot shim; not touching it"
    }
}
