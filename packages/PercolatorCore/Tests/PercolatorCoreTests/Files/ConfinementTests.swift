import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

@Suite(.timeLimit(.minutes(1))) struct ConfinementTests {
    /// `<temp>/root` with `Sources/a.swift`; `inside` → `Sources`, `out` → `<temp>/secret`, `outFile` → `<temp>/secret/key`.
    private func makeTree() throws -> (TempDir, URL) {
        let temp = try TempDir()
        let fm = FileManager.default
        let root = temp.url.appending(path: "root", directoryHint: .isDirectory)
        try fm.createDirectory(at: root.appending(path: "Sources"), withIntermediateDirectories: true)
        try "x".write(to: root.appending(path: "Sources/a.swift"), atomically: true, encoding: .utf8)
        let secret = temp.url.appending(path: "secret", directoryHint: .isDirectory)
        try fm.createDirectory(at: secret, withIntermediateDirectories: true)
        try "k".write(to: secret.appending(path: "key"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: root.appending(path: "inside").path, withDestinationPath: "Sources")
        try fm.createSymbolicLink(atPath: root.appending(path: "out").path, withDestinationPath: secret.path)
        try fm.createSymbolicLink(atPath: root.appending(path: "outFile").path, withDestinationPath: secret.appending(path: "key").path)
        return (temp, root)
    }

    private func code(_ path: String, in root: URL) -> ProtocolError.Code? {
        do {
            _ = try Confinement.resolve(relative: path, in: root)
            return nil
        } catch let error as ProtocolError {
            return error.code
        } catch {
            return .internalError
        }
    }

    /// `root/out/..` is the parent of `out`'s target (`<temp>`), not `root`: `..` applies after the link resolves.
    @Test func dotDotAfterALinkOutOfTheRootIsNotInsideTheRoot() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let base = root.canonicalized
        let escaped = URL(fileURLWithPath: base.path + "/out/..").canonicalized
        #expect(escaped.path == temp.url.canonicalized.path)
        #expect(!Confinement.isInside(escaped.path, base.path, caseInsensitive: base.isOnCaseInsensitiveVolume))
        // Through a missing component under the link too: `out/missing/../..` is `<temp>`, not `root`.
        let viaMissing = URL(fileURLWithPath: base.path + "/out/missing/../..").canonicalized
        #expect(viaMissing.path == temp.url.canonicalized.path)
        #expect(!Confinement.isInside(viaMissing.path, base.path, caseInsensitive: base.isOnCaseInsensitiveVolume))
        // A workspace whose root is spelled through such a link is confined to where the link really leads.
        let spelled = URL(fileURLWithPath: base.path + "/out/..", isDirectory: true)
        #expect(try Confinement.resolve(relative: "secret/key", in: spelled).path == temp.url.canonicalized.path + "/secret/key")
        #expect(code("root/../secret", in: spelled) == .outsideWorkspace)
    }

    @Test func theRootItselfAndPlainPathsResolveInside() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        #expect(try Confinement.resolve(relative: "", in: root).path == root.canonicalized.path)
        #expect(try Confinement.resolve(relative: "Sources/a.swift", in: root).path == root.canonicalized.path + "/Sources/a.swift")
        #expect(try Confinement.resolve(relative: "./Sources//a.swift", in: root).path == root.canonicalized.path + "/Sources/a.swift")
    }

    @Test func dotDotAbsoluteAndNULAreRefused() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        #expect(code("..", in: root) == .outsideWorkspace)
        #expect(code("Sources/../../secret/key", in: root) == .outsideWorkspace)
        // Even a `..` that would stay inside: clients only send paths the daemon listed.
        #expect(code("Sources/../Sources/a.swift", in: root) == .outsideWorkspace)
        #expect(code(temp.url.appending(path: "secret/key").path, in: root) == .outsideWorkspace)
        #expect(code("/etc/hosts", in: root) == .outsideWorkspace)
        #expect(code("Sources/a\0.swift", in: root) == .invalidRequest)
    }

    @Test func aSymlinkInsideResolvesToItsTargetAndOneOutsideIsRefused() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        #expect(try Confinement.resolve(relative: "inside/a.swift", in: root).path == root.canonicalized.path + "/Sources/a.swift")
        #expect(code("out", in: root) == .outsideWorkspace)
        #expect(code("out/key", in: root) == .outsideWorkspace)
        #expect(code("outFile", in: root) == .outsideWorkspace)
    }

    @Test func aMissingTargetResolvesThroughItsDeepestExistingAncestor() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        #expect(try Confinement.resolve(relative: "Sources/new/b.swift", in: root).path == root.canonicalized.path + "/Sources/new/b.swift")
        // A missing name under a link that leaves the root is still outside.
        #expect(code("out/missing/x", in: root) == .outsideWorkspace)
    }

    @Test func aRootReachedThroughASymlinkStillConfines() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let alias = temp.url.appending(path: "alias")
        try FileManager.default.createSymbolicLink(atPath: alias.path, withDestinationPath: root.path)
        #expect(try Confinement.resolve(relative: "Sources/a.swift", in: alias).path == root.canonicalized.path + "/Sources/a.swift")
        #expect(code("out", in: alias) == .outsideWorkspace)
    }

    @Test func insideIsComponentWiseWithTheVolumesCaseRule() {
        #expect(Confinement.isInside("/a/b", "/a/b", caseInsensitive: false))
        #expect(Confinement.isInside("/a/b/c", "/a/b", caseInsensitive: false))
        #expect(!Confinement.isInside("/a/bc", "/a/b", caseInsensitive: false))
        #expect(!Confinement.isInside("/a", "/a/b", caseInsensitive: false))
        #expect(Confinement.isInside("/A/b/C", "/a/B", caseInsensitive: true))
        #expect(!Confinement.isInside("/A/b/C", "/a/B", caseInsensitive: false))
    }

    @Test func chainedSymlinksAreFollowedAndTheFinalTargetChecked() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: root.appending(path: "hop2").path, withDestinationPath: "inside")
        try fm.createSymbolicLink(atPath: root.appending(path: "hop1").path, withDestinationPath: "hop2")
        #expect(try Confinement.resolve(relative: "hop1/a.swift", in: root).path == root.canonicalized.path + "/Sources/a.swift")
        try fm.createSymbolicLink(atPath: root.appending(path: "viaInside").path, withDestinationPath: "out")
        try fm.createSymbolicLink(atPath: root.appending(path: "chainOut").path, withDestinationPath: "viaInside")
        #expect(code("chainOut/key", in: root) == .outsideWorkspace)
        #expect(code("chainOut", in: root) == .outsideWorkspace)
    }

    @Test func aSiblingSharingTheRootsNamePrefixIsOutside() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let sibling = temp.url.appending(path: "root-evil", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "sib").path, withDestinationPath: sibling.path)
        #expect(code("sib", in: root) == .outsideWorkspace)
    }

    @Test func dotsAndEmptyComponentsAreDroppedAndTrailingSlashIsHarmless() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let base = root.canonicalized.path
        #expect(try Confinement.resolve(relative: ".", in: root).path == base)
        #expect(try Confinement.resolve(relative: "./", in: root).path == base)
        #expect(code("//", in: root) == .outsideWorkspace)
        #expect(try Confinement.resolve(relative: "Sources/", in: root).path == base + "/Sources")
        #expect(code("Sources/./..", in: root) == .outsideWorkspace)
        // `...` is an ordinary name, not a parent reference.
        #expect(code("...", in: root) == nil)
    }

    @Test func aSymlinkedAncestorOfAMissingTargetPointingOutsideIsRefused() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        #expect(code("out/a/b/c", in: root) == .outsideWorkspace)
        #expect(code("outFile/x", in: root) == .outsideWorkspace)
    }

    @Test func aDanglingSymlinkResolvesToItsOwnPathInside() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let missing = temp.url.appending(path: "outside/missing").path
        try FileManager.default.createSymbolicLink(atPath: root.appending(path: "dang").path, withDestinationPath: missing)
        let base = root.canonicalized.path
        // Pinned contract: canonicalization falls back to the link's own path; readers must open with O_NOFOLLOW_ANY.
        #expect(try Confinement.resolve(relative: "dang", in: root).path == base + "/dang")
        #expect(try Confinement.resolve(relative: "dang/x", in: root).path == base + "/dang/x")
    }

    @Test func insideComparesBytesWhereTheVolumeIsCaseSensitive() {
        let nfc = "caf\u{E9}"
        let nfd = "cafe\u{301}"
        #expect(Confinement.isInside("/\(nfc)/x", "/\(nfc)", caseInsensitive: false))
        #expect(!Confinement.isInside("/\(nfd)/x", "/\(nfc)", caseInsensitive: false))
    }

    @Test func theRefusalMessageDoesNotEchoTheClientPath() {
        do {
            _ = try Confinement.resolve(relative: "../secret-name", in: URL(filePath: "/tmp"))
            Issue.record("expected a throw")
        } catch let error as ProtocolError {
            #expect(!error.message.contains("secret-name"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    @Test func caseVariantsStayInsideOnlyWhereTheVolumeIgnoresCase() throws {
        let (temp, root) = try makeTree()
        defer { temp.remove() }
        let base = root.canonicalized
        let result = try Confinement.resolve(relative: "sources/NEW.swift", in: root)
        #expect(result.path.hasPrefix(base.path + "/"))
        if base.isOnCaseInsensitiveVolume {
            // A differently-cased name for a link that leaves the root is still that link.
            #expect(code("OUT/key", in: root) == .outsideWorkspace)
            #expect(try Confinement.resolve(relative: "SOURCES/a.swift", in: root).path.hasSuffix("/Sources/a.swift"))
        }
    }
}
