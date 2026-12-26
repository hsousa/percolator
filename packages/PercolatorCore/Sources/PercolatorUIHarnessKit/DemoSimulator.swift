import Foundation

/// The demo scene's real simulator (#1182): the Goose Alarm app compiled from a session's checkout (`swiftc` for the
/// simulator SDK, ad-hoc signed), a device the harness creates for the scene, booted with the app running. The harness
/// owns the device: `delete` removes it when the scene stops. Runs `/usr/bin/xcrun` directly (never the xcslot shims:
/// one small compile, a device no queue knows).
struct DemoSimulator: Sendable {
    let udid: String

    /// Builds the app from `checkout` into `buildDirectory` and returns the `.app`.
    static func buildApp(from checkout: URL, into buildDirectory: URL, world: DemoWorld) async throws -> URL {
        let app = buildDirectory.appending(path: "GooseAlarm.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let sdkVersion = deploymentTarget(sdkVersion: try await run(["/usr/bin/xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"]))
        let sources = try FileManager.default.contentsOfDirectory(atPath: checkout.appending(path: "Sources").path)
            .filter { $0.hasSuffix(".swift") }.sorted().map { checkout.appending(path: "Sources/\($0)").path }
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif
        _ = try await run(
            ["/usr/bin/xcrun", "--sdk", "iphonesimulator", "swiftc", "-parse-as-library", "-O",
             "-target", "\(arch)-apple-ios\(sdkVersion)-simulator", "-o", app.appending(path: "GooseAlarm").path] + sources)
        try DemoFiles.infoPlist(bundleID: world.simulator.bundleID, sdkVersion: sdkVersion).write(to: app.appending(path: "Info.plist"))
        let image = checkout.appending(path: world.diff.image)
        try FileManager.default.copyItem(at: image, to: app.appending(path: image.lastPathComponent))
        for icon in DemoFiles.appIcons {
            try GooseArt.iconPNG(size: icon.size).write(to: app.appending(path: icon.name))
        }
        _ = try await run(["/usr/bin/codesign", "--force", "--sign", "-", app.path])
        return app
    }

    /// A new iPhone (the newest Pro an installed iOS runtime runs), booted, its status bar at 9:41, `app` installed and launched.
    static func create(name: String, app: URL, bundleID: String) async throws -> DemoSimulator {
        let runtimes = try await run(["/usr/bin/xcrun", "simctl", "list", "runtimes", "-j"])
        guard let phone = phone(inRuntimesJSON: Data(runtimes.utf8)) else {
            let installed = try await run(["/usr/bin/xcrun", "simctl", "list", "runtimes"])
            throw FixtureError.unexpectedResponse("simctl: no installed iOS runtime runs an iPhone:\n\(installed)")
        }
        let udid = try await run(["/usr/bin/xcrun", "simctl", "create", name, phone.type, phone.runtime]).trimmingCharacters(in: .whitespacesAndNewlines)
        let device = DemoSimulator(udid: udid)
        do {
            _ = try await run(["/usr/bin/xcrun", "simctl", "boot", udid])
            _ = try await run(["/usr/bin/xcrun", "simctl", "bootstatus", udid, "-b"])
            _ = try await run(["/usr/bin/xcrun", "simctl", "status_bar", udid, "override", "--time", "9:41", "--batteryLevel", "100",
                               "--cellularBars", "4", "--wifiBars", "3"])
            _ = try await run(["/usr/bin/xcrun", "simctl", "install", udid, app.path])
            _ = try await run(["/usr/bin/xcrun", "simctl", "launch", udid, bundleID])
        } catch {
            await device.delete()
            throw error
        }
        return device
    }

    /// Shuts the device down and deletes it; failures ignored (it may already be gone).
    func delete() async {
        _ = try? await Self.run(["/usr/bin/xcrun", "simctl", "shutdown", udid])
        _ = try? await Self.run(["/usr/bin/xcrun", "simctl", "delete", udid])
    }

    /// The SDK's major version, `.0`: a runtime older than the SDK's point release (SDK 27.2, runtime 27.0) still installs it.
    static func deploymentTarget(sdkVersion: String) -> String {
        let major = sdkVersion.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".").first.map(String.init) ?? ""
        return "\(major.isEmpty ? "27" : major).0"
    }

    struct Phone: Equatable {
        var type: String
        var runtime: String
    }

    private struct RuntimeList: Decodable {
        struct Runtime: Decodable {
            var platform: String?
            var version: String
            var identifier: String
            var isAvailable: Bool
            var supportedDeviceTypes: [DeviceType]?
        }

        struct DeviceType: Decodable {
            var name: String
            var identifier: String
        }

        var runtimes: [Runtime]
    }

    /// The highest-numbered iPhone "Pro" (not Max) in `simctl list runtimes -j`, else the highest-numbered iPhone, on the
    /// newest runtime that runs it. By number, never by place: Xcode 27.3 turned simctl's lists around (#1584).
    static func phone(inRuntimesJSON data: Data) -> Phone? {
        guard let list = try? JSONDecoder().decode(RuntimeList.self, from: data) else { return nil }
        let runtimes = list.runtimes.filter { $0.isAvailable && $0.platform == "iOS" }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        let phones = runtimes.flatMap { runtime in
            (runtime.supportedDeviceTypes ?? []).filter { $0.name.hasPrefix("iPhone") }.map { (type: $0, runtime: runtime.identifier) }
        }
        let pros = phones.filter { $0.type.name.hasSuffix(" Pro") }
        let candidates = pros.isEmpty ? phones : pros
        let newest = candidates.map { modelNumber($0.type.name) }.max()
        return candidates.first { modelNumber($0.type.name) == newest }.map { Phone(type: $0.type.identifier, runtime: $0.runtime) }
    }

    /// 17 in "iPhone 17 Pro" and "iPhone 17e"; 0 for a name without one ("iPhone Air").
    private static func modelNumber(_ name: String) -> Int {
        Int(name.dropFirst("iPhone ".count).prefix { $0.isNumber }) ?? 0
    }

    /// Runs `arguments` (absolute executable first) and returns its standard output (`simctl` warns on standard error);
    /// a non-zero exit throws with both.
    static func run(_ arguments: [String]) async throws -> String {
        let (status, output, errors) = try await OffPool.run { () throws -> (Int32, String, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: arguments[0])
            process.arguments = Array(arguments.dropFirst())
            let errorFile = FileManager.default.temporaryDirectory.appending(path: "demo-\(UUID().uuidString).stderr")
            FileManager.default.createFile(atPath: errorFile.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: errorFile) }
            let errorHandle = try FileHandle(forWritingTo: errorFile)
            defer { try? errorHandle.close() }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errorHandle
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let errors = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
            return (process.terminationStatus, String(decoding: data, as: UTF8.self), errors)
        }
        guard status == 0 else {
            throw FixtureError.unexpectedResponse("\(arguments.joined(separator: " ")) exited \(status): \(output)\(errors)")
        }
        return output
    }
}
