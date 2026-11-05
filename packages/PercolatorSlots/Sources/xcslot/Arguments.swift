import Darwin
import Foundation
import Slots

/// Exit codes (spec §1 CLI): the child's own status otherwise.
enum ExitCode {
    static let ok: Int32 = 0
    /// Runtime failure of a non-`run` command (store unreadable, simulator delete failed).
    static let failure: Int32 = 1
    /// `EX_USAGE`: bad arguments, pool lock-order violation.
    static let usage: Int32 = 64
    /// `EX_TEMPFAIL`: gave up waiting for a slot.
    static let gaveUp: Int32 = 75
    static let notExecutable: Int32 = 126
    static let notFound: Int32 = 127
}

enum Console {
    static func error(_ line: String) {
        FileHandle.standardError.write(Data((line + "\n").utf8))
    }

    static func out(_ text: String) {
        FileHandle.standardOutput.write(Data((text.hasSuffix("\n") ? text : text + "\n").utf8))
    }
}

enum Paths {
    static var currentDirectory: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true) }

    /// `realpath` of `path` (relative to the cwd), else its standardized absolute form.
    static func canonical(_ path: String) -> String {
        let absolute = URL(fileURLWithPath: path, relativeTo: currentDirectory).standardizedFileURL.path
        guard let resolved = realpath(absolute, nil) else { return absolute }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}

extension Error {
    /// Short human reason for `queue unavailable (…)` and similar lines.
    var reason: String {
        switch self as? SlotError {
        case .system(let what, let code): "\(what): \(String(cString: strerror(code)))"
        case .invalidPool(let pool): "invalid pool \(pool)"
        case .seqExhausted(let pool): "sequence exhausted in pool \(pool)"
        case .released: "ticket released"
        case .invalidConfig(let reason): "invalid config: \(reason)"
        case nil: "\(self)"
        }
    }
}

/// JSON for `--json` outputs: ISO 8601 dates, sorted keys.
enum JSONOutput {
    static func encode(_ value: some Encodable) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
