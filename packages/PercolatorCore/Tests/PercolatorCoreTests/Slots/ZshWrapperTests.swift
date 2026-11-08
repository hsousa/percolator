import Foundation
@testable import PercolatorCore
import Testing

@Suite(.timeLimit(.minutes(1))) struct ZshWrapperTests {
    struct Rig {
        let temp: TempDir
        let shims: URL
        let wrapper: URL
        let binary: URL

        init() throws {
            temp = try TempDir()
            shims = temp.url.appending(path: "home/xcslot/shims")
            wrapper = temp.url.appending(path: "home/xcslot/zsh")
            binary = temp.url.appending(path: "bin/xcslot")
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: binary)
            #expect(chmod(binary.path, 0o755) == 0)
        }

        var daemonShims: DaemonShims { DaemonShims(directory: shims, binary: binary) }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    @Test func zshrcTextIsPinned() {
        #expect(ZshWrapper.render(".zshrc") == #"""
        # percolator-zdotdir v1: Percolator's zsh startup wrapper (xcslot shims first on PATH). A pass-through without PERCOLATOR_SHIMS_DIR.
        __percolator_zdotdir=$ZDOTDIR
        if [[ -n ${PERCOLATOR_USER_ZDOTDIR-} ]]; then ZDOTDIR=$PERCOLATOR_USER_ZDOTDIR; else unset ZDOTDIR; fi
        if [[ ${HISTFILE-} == "$__percolator_zdotdir/.zsh_history" ]]; then HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history; fi
        if [[ -r ${ZDOTDIR:-$HOME}/.zshrc ]]; then
          __percolator_argzero=${options[functionargzero]}
          unsetopt function_argzero
          source -- "${ZDOTDIR:-$HOME}/.zshrc"
          if [[ $__percolator_argzero == on ]]; then setopt function_argzero; fi
          unset __percolator_argzero
        fi
        if [[ -n ${ZDOTDIR-} && $ZDOTDIR != "$__percolator_zdotdir" ]]; then export PERCOLATOR_USER_ZDOTDIR=$ZDOTDIR; fi
        export ZDOTDIR=$__percolator_zdotdir
        unset __percolator_zdotdir
        if [[ -n ${PERCOLATOR_SHIMS_DIR-} ]]; then path=("$PERCOLATOR_SHIMS_DIR" "${(@)path[@]:#${~${(b)PERCOLATOR_SHIMS_DIR}}}"); fi

        """#)
    }

    @Test func otherFilesHaveNoHistoryLineAndSourceTheirOwnName() {
        #expect(ZshWrapper.render(".zshenv") == #"""
        # percolator-zdotdir v1: Percolator's zsh startup wrapper (xcslot shims first on PATH). A pass-through without PERCOLATOR_SHIMS_DIR.
        __percolator_zdotdir=$ZDOTDIR
        if [[ -n ${PERCOLATOR_USER_ZDOTDIR-} ]]; then ZDOTDIR=$PERCOLATOR_USER_ZDOTDIR; else unset ZDOTDIR; fi
        if [[ -r ${ZDOTDIR:-$HOME}/.zshenv ]]; then
          __percolator_argzero=${options[functionargzero]}
          unsetopt function_argzero
          source -- "${ZDOTDIR:-$HOME}/.zshenv"
          if [[ $__percolator_argzero == on ]]; then setopt function_argzero; fi
          unset __percolator_argzero
        fi
        if [[ -n ${ZDOTDIR-} && $ZDOTDIR != "$__percolator_zdotdir" ]]; then export PERCOLATOR_USER_ZDOTDIR=$ZDOTDIR; fi
        export ZDOTDIR=$__percolator_zdotdir
        unset __percolator_zdotdir
        if [[ -n ${PERCOLATOR_SHIMS_DIR-} ]]; then path=("$PERCOLATOR_SHIMS_DIR" "${(@)path[@]:#${~${(b)PERCOLATOR_SHIMS_DIR}}}"); fi

        """#)
        for file in ZshWrapper.files {
            let text = ZshWrapper.render(file)
            #expect(text.hasPrefix("# percolator-zdotdir v1"))
            #expect(text.contains(#"source -- "${ZDOTDIR:-$HOME}/\#(file)""#))
            #expect(text.contains("HISTFILE") == (file == ".zshrc"))
        }
    }

    @Test func enabledWritesTheWrapperAndSetsTheVariables() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let env = rig.daemonShims.apply(to: ["PATH": "/usr/bin", "HOME": "/h"], enabled: true)
        #expect(env["ZDOTDIR"] == rig.wrapper.path)
        #expect(env["PERCOLATOR_SHIMS_DIR"] == rig.shims.path)
        #expect(env["PERCOLATOR_USER_ZDOTDIR"] == nil)
        #expect(env["PATH"] == rig.shims.path + ":/usr/bin")
        for file in ZshWrapper.files {
            #expect(try String(contentsOf: rig.wrapper.appending(path: file), encoding: .utf8) == ZshWrapper.render(file))
        }
        // Idempotent, no temp leftovers.
        #expect(rig.daemonShims.apply(to: ["PATH": "/usr/bin", "HOME": "/h"], enabled: true) == env)
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.wrapper.path).sorted() == ZshWrapper.files.sorted())
    }

    @Test func staleWrapperFileIsRewritten() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = rig.daemonShims.apply(to: [:], enabled: true)
        let zshrc = rig.wrapper.appending(path: ".zshrc")
        try "# percolator-zdotdir v0\n".write(to: zshrc, atomically: true, encoding: .utf8)
        _ = rig.daemonShims.apply(to: [:], enabled: true)
        #expect(try String(contentsOf: zshrc, encoding: .utf8) == ZshWrapper.render(".zshrc"))
    }

    @Test func inheritedUserZdotdirIsPassedOn() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let env = rig.daemonShims.apply(to: ["ZDOTDIR": "/u/zsh"], enabled: true)
        #expect(env["PERCOLATOR_USER_ZDOTDIR"] == "/u/zsh")
        #expect(env["ZDOTDIR"] == rig.wrapper.path)
        // An empty one means $HOME.
        #expect(rig.daemonShims.apply(to: ["ZDOTDIR": ""], enabled: true)["PERCOLATOR_USER_ZDOTDIR"] == nil)
    }

    /// Started from a Percolator terminal: `ZDOTDIR` is the wrapper, the user's value is in `PERCOLATOR_USER_ZDOTDIR`.
    @Test func inheritedWrapperZdotdirFallsBackToTheUserVariable() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let inherited = ["ZDOTDIR": rig.wrapper.path, "PERCOLATOR_USER_ZDOTDIR": "/u/zsh", "PERCOLATOR_SHIMS_DIR": "/old"]
        let on = rig.daemonShims.apply(to: inherited, enabled: true)
        #expect(on["PERCOLATOR_USER_ZDOTDIR"] == "/u/zsh")
        #expect(on["ZDOTDIR"] == rig.wrapper.path)
        #expect(on["PERCOLATOR_SHIMS_DIR"] == rig.shims.path)
        let off = rig.daemonShims.apply(to: inherited, enabled: false)
        #expect(off["ZDOTDIR"] == "/u/zsh")
        #expect(off["PERCOLATOR_USER_ZDOTDIR"] == nil)
        #expect(off["PERCOLATOR_SHIMS_DIR"] == nil)
        // No user value → no ZDOTDIR at all (= $HOME).
        let bare = rig.daemonShims.apply(to: ["ZDOTDIR": rig.wrapper.path, "PATH": "/usr/bin"], enabled: false)
        #expect(bare == ["PATH": "/usr/bin"])
    }

    /// Another Percolator home's wrapper (Debug daemon started from a Release terminal) is never the user's value: a wrapper
    /// sourcing a wrapper would recurse.
    @Test func otherHomesWrapperIsNotTakenForTheUsers() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        // Recognised by its marked `.zshenv` (the path alone doesn't look like one).
        let other = rig.temp.url.appending(path: "other/zdot")
        try ZshWrapper.install(into: other)
        let on = rig.daemonShims.apply(to: ["ZDOTDIR": other.path, "PERCOLATOR_USER_ZDOTDIR": other.path], enabled: true)
        #expect(on["PERCOLATOR_USER_ZDOTDIR"] == nil)
        let recovered = rig.daemonShims.apply(to: ["ZDOTDIR": other.path, "PERCOLATOR_USER_ZDOTDIR": "/u"], enabled: true)
        #expect(recovered["PERCOLATOR_USER_ZDOTDIR"] == "/u")
        let off = rig.daemonShims.apply(to: ["ZDOTDIR": other.path, "PERCOLATOR_USER_ZDOTDIR": "/u"], enabled: false)
        #expect(off["ZDOTDIR"] == "/u")
    }

    /// A dead home's wrapper (Debug inheriting a removed Release wrapper): recognised by its `/xcslot/zsh` path alone.
    @Test func goneWrapperPathIsNotTakenForTheUsers() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let gone = rig.temp.url.appending(path: "gone/xcslot/zsh").path
        #expect(!rig.exists(URL(filePath: gone)))
        let on = rig.daemonShims.apply(to: ["ZDOTDIR": gone, "PERCOLATOR_USER_ZDOTDIR": gone + "/"], enabled: true)
        #expect(on["PERCOLATOR_USER_ZDOTDIR"] == nil)
        #expect(on["ZDOTDIR"] == rig.wrapper.path)
        let off = rig.daemonShims.apply(to: ["ZDOTDIR": gone, "PERCOLATOR_USER_ZDOTDIR": "/u"], enabled: false)
        #expect(off == ["ZDOTDIR": "/u"])
        #expect(rig.daemonShims.apply(to: ["ZDOTDIR": gone], enabled: false).isEmpty)
    }

    /// Running shells keep `ZDOTDIR` pointing at the wrapper, so turning the shims off never removes it.
    @Test func disabledKeepsTheWrapperFilesAndSetsNoVariables() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = rig.daemonShims.apply(to: [:], enabled: true)
        let env = rig.daemonShims.apply(to: ["PATH": "/usr/bin", "ZDOTDIR": "/u/zsh", "PERCOLATOR_SHIMS_DIR": "/x"], enabled: false)
        #expect(env == ["PATH": "/usr/bin", "ZDOTDIR": "/u/zsh"])
        for file in ZshWrapper.files {
            #expect(try String(contentsOf: rig.wrapper.appending(path: file), encoding: .utf8) == ZshWrapper.render(file))
        }
        #expect(!rig.exists(rig.shims))
    }

    @Test func noBinaryKeepsTheWrapperFilesAndSetsNoVariables() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = rig.daemonShims.apply(to: [:], enabled: true)
        let env = DaemonShims(directory: rig.shims, binary: nil).apply(to: ["PATH": "/usr/bin"], enabled: true)
        #expect(env == ["PATH": "/usr/bin"])
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.wrapper.path).sorted() == ZshWrapper.files.sorted())
    }

    @Test func disabledWritesNoWrapper() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        _ = rig.daemonShims.apply(to: ["PATH": "/usr/bin"], enabled: false)
        #expect(!rig.exists(rig.wrapper))
    }

    @Test func wrapperWriteFailureKeepsShimmedPathWithoutZdotdir() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.wrapper.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a dir".utf8).write(to: rig.wrapper)
        let env = rig.daemonShims.apply(to: ["PATH": "/usr/bin", "PERCOLATOR_SHIMS_DIR": "/x"], enabled: true)
        #expect(env == ["PATH": rig.shims.path + ":/usr/bin"])
        // Disabling leaves the foreign file alone.
        _ = rig.daemonShims.apply(to: [:], enabled: false)
        #expect(try Data(contentsOf: rig.wrapper) == Data("not a dir".utf8))
    }

    @Test func shimsInstallFailureClearsTheVariables() throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try FileManager.default.createDirectory(at: rig.shims, withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho mine\n".utf8).write(to: rig.shims.appending(path: "swift"))
        let env = rig.daemonShims.apply(to: ["PATH": "/usr/bin", "ZDOTDIR": rig.wrapper.path], enabled: true)
        #expect(env == ["PATH": "/usr/bin"])
    }

    @Test func concurrentAppliesLeaveOneCompleteWrapper() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let shims = rig.daemonShims
        let dirs = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<16 { group.addTask { shims.apply(to: ["PATH": "/usr/bin"], enabled: true)["ZDOTDIR"] } }
            return await group.reduce(into: [String?]()) { $0.append($1) }
        }
        #expect(dirs.allSatisfy { $0 == rig.wrapper.path })
        #expect(try FileManager.default.contentsOfDirectory(atPath: rig.wrapper.path).sorted() == ZshWrapper.files.sorted())
    }
}
