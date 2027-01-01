#if os(macOS)
import Darwin
import Foundation
import Security

/// Who is at the other end of the issue link (#1709, ADR 0076). Never makes anyone the person (ADR 0005): a program running as
/// the person can get around both checks, and would learn only what the section shows.
enum CodeSignature {
    /// The process at the other end of the connected Unix socket `fd` satisfies the designated requirement of the program at
    /// `url`: the same signer and name, or for an ad hoc build the same file.
    static func peer(of fd: Int32, isProgramAt url: URL) -> Bool {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(fd, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0, length == socklen_t(MemoryLayout<audit_token_t>.size) else { return false }
        let data = withUnsafeBytes(of: &token) { Data($0) }
        var program: SecStaticCode?
        var requirement: SecRequirement?
        var process: SecCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &program) == errSecSuccess, let program,
              SecCodeCopyDesignatedRequirement(program, [], &requirement) == errSecSuccess, let requirement,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: data] as CFDictionary, [], &process) == errSecSuccess,
              let process else { return false }
        return SecCodeCheckValidity(process, [], requirement) == errSecSuccess
    }

    /// The program file process `pid` runs satisfies `requirement`. The file, not the running code: a browser replaces itself on
    /// disk while it runs, which makes the running code invalid until it restarts. Its
    /// old file deleted (a reinstall): the one now at the path it was started from.
    static func program(of pid: pid_t, satisfies requirement: String) -> Bool {
        guard let path = filePath(of: pid) ?? launchPath(of: pid) else { return false }
        var program: SecStaticCode?
        var wanted: SecRequirement?
        guard SecStaticCodeCreateWithPath(URL(filePath: path) as CFURL, [], &program) == errSecSuccess, let program,
              SecRequirementCreateWithString(requirement as CFString, [], &wanted) == errSecSuccess, let wanted else { return false }
        return SecStaticCodeCheckValidity(program, SecCSFlags(rawValue: kSecCSBasicValidateOnly), wanted) == errSecSuccess
    }

    /// Nil once the file was deleted.
    private static func filePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// The path the process was started with (`KERN_PROCARGS2`: the argument count, then the path).
    static func launchPath(of pid: pid_t) -> String? {
        var name = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&name, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&name, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        let path = buffer.prefix(size).dropFirst(MemoryLayout<Int32>.size).prefix { $0 != 0 }
        return path.first == UInt8(ascii: "/") ? String(decoding: path, as: UTF8.self) : nil
    }
}
#endif
