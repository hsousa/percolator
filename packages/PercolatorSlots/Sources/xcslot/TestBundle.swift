import Foundation
import Slots

/// An `xcodebuild` run's result bundle: where it is and what it holds, through `xcresulttool` (`XCSLOT_XCRUN`: test hook).
struct TestBundle {
    let path: String
    let environment: [String: String]

    private static let timeout = 60

    /// The bundle of the run of `command` that started at `start`: `-resultBundlePath`, else the path it printed, else (with
    /// `-quiet` it prints none; only when `searching`, as it may be another run's) the only bundle written since then in its
    /// DerivedData. An older one is an earlier run's (`xcodebuild` refuses an existing path). nil = unknown.
    static func locate(
        command: [String], environment: [String: String], printed: String?, start: Date, searching: Bool
    ) -> TestBundle? {
        func isNew(_ path: String) -> Bool {
            ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date).map { $0 >= start } == true
        }
        guard let build = BuildCommand.parse(command), build.tool == .xcodebuild else { return nil }
        if let option = build.arguments.lastIndex(of: "-resultBundlePath"), option + 1 < build.arguments.count {
            let path = URL(fileURLWithPath: build.arguments[option + 1], relativeTo: Paths.currentDirectory).path
            return [path, path + ".xcresult"].first(where: isNew).map { TestBundle(path: $0, environment: environment) }
        }
        if let printed { return isNew(printed) ? TestBundle(path: printed, environment: environment) : nil }
        guard searching, case .xcode(let derivedData, _)? = BuildState.probe(
            command: command, environment: environment.filter { $0.key != BuildState.folderVariable }, cwd: Paths.currentDirectory.path,
            derivedDataRoot: DerivedData.root(environment: environment)
        ) else { return nil }
        let folder = URL(fileURLWithPath: derivedData).appending(path: "Logs/Test")
        let written = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "xcresult" && isNew($0.path) }
        return written.count == 1 ? TestBundle(path: written[0].path, environment: environment) : nil
    }

    func summary() -> TestBundleSummary? { read("summary") }
    func tests() -> TestBundleTests? { read("tests") }

    private func read<T: Decodable>(_ part: String) -> T? {
        let xcrun = environment["XCSLOT_XCRUN"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/xcrun"
        let output = SimCommand.run(
            xcrun, ["xcresulttool", "get", "test-results", part, "--path", path, "--compact"], timeout: Self.timeout
        )
        guard output.launchError == nil, output.status == 0 else { return nil }
        return try? JSONDecoder().decode(T.self, from: output.stdout)
    }
}
