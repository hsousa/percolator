import Foundation
import Testing
@testable import PercolatorSimWorkerKit

private let runner = ProcessCommandRunner(developerDir: DeveloperDirectory.resolve)

private func sdkPath(_ sdk: String) -> String? {
    guard let result = try? runner.runBlocking("/usr/bin/xcrun", ["--sdk", sdk, "--show-sdk-path"], timeout: .seconds(30)),
          result.status == 0, result.stdout.hasPrefix("/") else { return nil }
    return result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}

private let simulatorSDK = sdkPath("iphonesimulator")
private let macSDK = sdkPath("macosx")

private func scratch() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("axsrc-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// The real ObjC helper source against real toolchains. Nothing here touches a simulator.
@Suite(.timeLimit(.minutes(5))) struct AXSettingsSourceCompileTests {
    @Test(.enabled(if: simulatorSDK != nil), .timeLimit(.minutes(5)))
    func compilesForTheIPhoneSimulatorSDKWithZeroWarnings() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("ax.m"), output = dir.appendingPathComponent("ax")
        try Data(AXSettingsSource.text.utf8).write(to: source)
        let sdk = SDKIdentity(path: try #require(simulatorSDK), version: "x", build: "y")
        let args = AXSettingsHelper.compileArguments(sdk: sdk, source: source, output: output) + ["-Wall"]
        let result = try await runner.run("/usr/bin/xcrun", args, timeout: .seconds(240))
        #expect(result.status == 0, "\(result.stderr)")
        #expect(!result.stderr.contains("warning"), "\(result.stderr)")
        #expect(FileManager.default.isExecutableFile(atPath: output.path))
    }

    /// Every symbol the helper dlsyms (stored without the leading underscore, `dlsym` prepends one) must be exported
    /// by the SDK's `libAccessibility.tbd` as `__<name>`.
    @Test(.enabled(if: simulatorSDK != nil))
    func everyDlsymNameIsExportedBySDKLibAccessibility() throws {
        let tbd = try String(contentsOfFile: try #require(simulatorSDK) + "/usr/lib/libAccessibility.tbd", encoding: .utf8)
        let exported = Set(tbd.components(separatedBy: CharacterSet(charactersIn: ", \n[]'\"")))
        let names = AXSettingsSource.text.matches(of: /"(AXS[A-Za-z]+)"/).map { String($0.output.1) }
        #expect(names.count >= 20)
        for name in names { #expect(exported.contains("__" + name), "\(name) missing from libAccessibility.tbd") }
    }

    // MARK: Host build (macOS SDK) exercising exit codes without a simulator

    private func hostBinary(libPath: String) async throws -> (URL, URL) {
        let dir = try scratch()
        let source = dir.appendingPathComponent("ax.m"), output = dir.appendingPathComponent("ax")
        try Data(AXSettingsSource.text.utf8).write(to: source)
        let result = try await runner.run("/usr/bin/xcrun", [
            "--sdk", "macosx", "clang", "-fobjc-arc", "-Wall", "-framework", "Foundation", "-DAX_LIB_PATH=\"\(libPath)\"",
            "-o", output.path, source.path,
        ], timeout: .seconds(240))
        #expect(result.status == 0, "\(result.stderr)")
        return (dir, output)
    }

    @Test(.enabled(if: macSDK != nil), .timeLimit(.minutes(5)))
    func usageErrorsExitOneWithoutTouchingTheLibrary() async throws {
        let (dir, binary) = try await hostBinary(libPath: "/nonexistent/libAccessibility.dylib")
        defer { try? FileManager.default.removeItem(at: dir) }
        for args in [[], ["bogus"], ["get"], ["get", "bogus"], ["set", "reduceMotion"], ["set", "reduceMotion", "maybe"],
                     ["set", "colorFilter", "sepia"], ["status", "extra"]] as [[String]] {
            let result = try await runner.run(binary.path, args, timeout: .seconds(10))
            #expect(result.status == 1, "args \(args): \(result.stderr)")
            #expect(!result.stderr.contains("unavailable"), "usage must be rejected before dlopen: \(args)")
        }
    }

    @Test(.enabled(if: macSDK != nil), .timeLimit(.minutes(5)))
    func missingLibraryExitsTwo() async throws {
        let (dir, binary) = try await hostBinary(libPath: "/nonexistent/libAccessibility.dylib")
        defer { try? FileManager.default.removeItem(at: dir) }
        for args in [["status"], ["get", "reduceMotion"], ["get", "colorFilter"], ["set", "voiceOver", "on"], ["set", "colorFilter", "none"]] {
            let result = try await runner.run(binary.path, args, timeout: .seconds(10))
            #expect(result.status == 2, "args \(args)")
            #expect(result.stderr.contains("unavailable"))
            #expect(result.stdout.isEmpty)
        }
    }

    @Test(.enabled(if: macSDK != nil), .timeLimit(.minutes(5)))
    func missingSymbolExitsTwoBeforeAnyWrite() async throws {
        // libSystem loads but exports none of the AXS symbols.
        let (dir, binary) = try await hostBinary(libPath: "/usr/lib/libSystem.B.dylib")
        defer { try? FileManager.default.removeItem(at: dir) }
        for args in [["status"], ["get", "reduceMotion"], ["get", "colorFilter"], ["set", "buttonShapes", "on"],
                     ["set", "colorFilter", "protanopia"], ["set", "colorFilter", "none"], ["set", "colorFilter", "grayscale"]] {
            let result = try await runner.run(binary.path, args, timeout: .seconds(10))
            #expect(result.status == 2, "args \(args)")
            #expect(result.stderr.contains("missing symbol _AXS"))
            #expect(result.stdout.isEmpty)
        }
    }

    // MARK: Colour filter ordering against a fake libAccessibility (host build)

    /// A stand-in libAccessibility modelling the risky behaviour: `_AXSGrayscaleSetEnabled(x)` also sets the master
    /// switch to `x` (so a late `grayscale(false)` would clear the master). Every call is appended to `log`.
    private static func fakeLibrary(log: URL) -> String {
        let filters = ["RedGreen", "GreenRed", "BlueYellow"]
        var lines = [
            "#include <stdio.h>", "#include <CoreFoundation/CoreFoundation.h>",
            "static Boolean master, grayscale, filters[3];",
            "static void note(const char *name, int value) { FILE *f = fopen(\"\(log.path)\", \"a\"); if (f) { fprintf(f, \"%s %d\\n\", name, value); fclose(f); } }",
            "void _AXSDisplayFilterColorSetEnabled(Boolean on) { note(\"master\", on); master = on; }",
            "Boolean _AXSDisplayFilterColorEnabled(void) { return master; }",
            "void _AXSGrayscaleSetEnabled(Boolean on) { note(\"grayscale\", on); grayscale = on; master = on; }",
            "Boolean _AXSGrayscaleEnabled(void) { return grayscale; }",
        ]
        for (index, name) in filters.enumerated() {
            lines.append("void _AXS\(name)FilterSetEnabled(Boolean on) { note(\"\(name)\", on); filters[\(index)] = on; }")
            lines.append("Boolean _AXS\(name)FilterEnabled(void) { return filters[\(index)]; }")
            lines.append("void _AXS\(name)FilterSetIntensity(double v) { note(\"\(name)Intensity\", (int)v); }")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    @Test(.enabled(if: macSDK != nil), .timeLimit(.minutes(5)))
    func colourFiltersDisableTheOthersBeforeEnablingTheChosenOneAndTheMaster() async throws {
        let dir = try scratch()
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = dir.appendingPathComponent("calls.log")
        let libSource = dir.appendingPathComponent("fake.c"), lib = dir.appendingPathComponent("libfake.dylib")
        try Data(Self.fakeLibrary(log: log).utf8).write(to: libSource)
        let built = try await runner.run("/usr/bin/xcrun", [
            "--sdk", "macosx", "clang", "-dynamiclib", "-framework", "CoreFoundation", "-o", lib.path, libSource.path,
        ], timeout: .seconds(240))
        try #require(built.status == 0, "\(built.stderr)")
        let (binDir, binary) = try await hostBinary(libPath: lib.path)
        defer { try? FileManager.default.removeItem(at: binDir) }
        let names = ["grayscale": "grayscale", "protanopia": "RedGreen", "deuteranopia": "GreenRed", "tritanopia": "BlueYellow"]
        for (value, chosen) in names {
            try? FileManager.default.removeItem(at: log)
            let result = try await runner.run(binary.path, ["set", "colorFilter", value], timeout: .seconds(10))
            #expect(result.status == 0, "\(value): \(result.stderr)")
            #expect(result.stdout == "colorFilter=\(value)\n", "\(value): read-back \(result.stdout)")
            let calls = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
            let enable = try #require(calls.firstIndex(of: "\(chosen) 1"), "\(value): \(calls)")
            for other in names.values where other != chosen {
                let disable = try #require(calls.firstIndex(of: "\(other) 0"), "\(value): \(other) never disabled: \(calls)")
                #expect(disable < enable, "\(value): \(other) disabled after enabling \(chosen): \(calls)")
            }
            #expect(calls.last == "master 1", "\(value): master must be enabled last: \(calls)")
        }
        try? FileManager.default.removeItem(at: log)
        let none = try await runner.run(binary.path, ["set", "colorFilter", "none"], timeout: .seconds(10))
        #expect(none.stdout == "colorFilter=none\n")
        let calls = ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        #expect(calls.last == "master 0", "none: \(calls)")
    }
}
