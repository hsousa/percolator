import Foundation
import PercolatorProtocol
import SlotsClient

/// The host's golden VM images (ADR 0029) as `disk.usage`/`disk.reclaim` see them (#1044).
protocol VMImageManaging: Sendable {
    /// The images now (empty: no Tart or none); nil = `xcslot` couldn't tell.
    func images() async -> [DiskVMImage]?
    /// Deletes the image of Xcode `build`; why it stayed, else nil.
    func delete(build: String) async -> String?
}

/// Through the bundled `xcslot`, which owns the images and their locks.
struct XcslotVMImages: VMImageManaging {
    var binary: URL
    /// The agents' environment: where `tart`, `XCSLOT_*` and `DEVELOPER_DIR` are set as in a terminal.
    var environment: @Sendable () async -> [String: String]
    var runner: any CommandRunning = ProcessRunner()

    static let statusTimeout = Duration.seconds(10)
    /// Past xcslot's own limit on `tart delete` (300 s).
    static let deleteTimeout = Duration.seconds(330)

    /// `status --json`; nil when `xcslot` didn't answer it.
    func status() async -> SlotsVMImages.Status? {
        guard let result = try? await run(["vm", "image", "status", "--json"], timeout: Self.statusTimeout), result.status == 0
        else { return nil }
        return try? JSONDecoder().decode(SlotsVMImages.Status.self, from: Data(result.stdout.utf8))
    }

    func images() async -> [DiskVMImage]? {
        guard let status = await status() else { return nil }
        guard status.tart else { return [] }
        return status.images.map { image in
            DiskVMImage(
                build: image.build, name: image.name, sizeBytes: image.sizeBytes,
                current: status.currentBuild.map { $0 == image.build })
        }
    }

    func delete(build: String) async -> String? {
        // It becomes an argument: never an option or a path.
        guard SlotsVMImages.isBuild(build) else { return "Not an Xcode build" }
        do {
            let result = try await run(["vm", "image", "delete", build], timeout: Self.deleteTimeout)
            return result.status == 0 ? nil : Self.reason(result.stderr)
        } catch is CommandTimedOut {
            return "Deleting the image took too long"
        } catch {
            return "xcslot couldn't delete the image"
        }
    }

    private func run(_ arguments: [String], timeout: Duration) async throws -> CommandResult {
        try await runner.run(binary, arguments: arguments, currentDirectory: nil, environment: await environment(), timeout: timeout)
    }

    /// The last `xcslot: … failed: <why>` line's why.
    private static func reason(_ stderr: String) -> String {
        let marker = " failed: "
        guard let line = stderr.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("xcslot: ") && $0.contains(marker) }),
              let range = line.range(of: marker) else { return "xcslot couldn't delete the image" }
        return String(line[range.upperBound...])
    }
}
