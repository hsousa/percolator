import Foundation

/// What a shim says about one test command it ran, for scripts that must know that tests really ran (#1606): one JSON line
/// appended to the file `XCSLOT_TEST_REPORT` names. No line = nothing is known (an older `xcslot`, no shim, an option
/// `TestRerun` doesn't work with), never a pass. Additive only, like the JSON APIs.
public struct TestReport: Codable, Equatable, Sendable {
    public static let variable = "XCSLOT_TEST_REPORT"

    public var api = 1
    public var kind = "testReport"
    /// `swift` or `xcodebuild`.
    public var tool: String
    public var label: String?
    /// The command's exit status, as its caller gets it.
    public var exit: Int32 = 0
    /// Exit 0, and the tool's own records show that every test target that started finished, at least one test ran and each
    /// passed, on the second run at the latest. With `swift test`, a target that quit before its first test, and XCTest, leave
    /// no record.
    public private(set) var proven = false
    /// Why not `proven`.
    public private(set) var reason: String? = "nothing is known about the run"
    /// Tests the first run ran.
    public var testCount = 0
    /// Failed in the first run; `flakyTests`: those, when all of them then passed.
    public var failedTests: [String] = []
    public var flakyTests: [String] = []

    public init(tool: String, label: String?) {
        self.tool = tool
        self.label = label
    }

    public mutating func prove() {
        proven = true
        reason = nil
    }

    public mutating func refuse(_ reason: String) {
        proven = false
        self.reason = reason
    }

    public static func path(_ environment: [String: String]) -> String? {
        environment[variable].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// One write, so lines of parallel commands never mix.
    public func append(to path: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = try encoder.encode(self) + Data([0x0A])
        let file = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
        guard file >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(file) }
        let written = line.withUnsafeBytes { write(file, $0.baseAddress, $0.count) }
        guard written == line.count else { throw POSIXError(.EIO) }
    }
}
