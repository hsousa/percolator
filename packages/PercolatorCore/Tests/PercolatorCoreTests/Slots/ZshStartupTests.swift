import Foundation
@testable import PercolatorCore
import Testing

/// Real `/bin/zsh` (real `/etc/zprofile` + `path_helper`, `/etc/zshrc`) started with the env `DaemonShims.apply` builds,
/// in a temp `HOME` with hand-written user startup files (never the developer's): the shims stay first on PATH in every
/// shell kind and the user's files run as without the wrapper. The Percolator home has a space and glob characters.
@Suite(.timeLimit(.minutes(1))) struct ZshStartupTests {
    struct Rig {
        let temp: TempDir
        let home: URL
        let shims: URL
        let wrapper: URL
        let binary: URL
        /// Matches the shims dir as a glob pattern (`[home]` = `h`, `*` = ""), never as a literal.
        let lookalike: String

        init() throws {
            temp = try TempDir()
            home = temp.url.appending(path: "home", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            shims = temp.url.appending(path: "pc [home]*/xcslot/shims", directoryHint: .isDirectory)
            wrapper = temp.url.appending(path: "pc [home]*/xcslot/zsh", directoryHint: .isDirectory)
            lookalike = temp.url.appending(path: "pc h/xcslot/shims").path
            binary = temp.url.appending(path: "bin/xcslot")
            try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: binary)
            #expect(chmod(binary.path, 0o755) == 0)
        }

        /// Clean env: PATH, HOME (+ `extra`) through `apply`, then `TERM=dumb`.
        func environment(_ extra: [String: String] = [:]) -> [String: String] {
            var inherited = ["PATH": "/usr/bin:/bin", "HOME": home.path]
            inherited.merge(extra) { _, new in new }
            var env = DaemonShims(directory: shims, zshDirectory: wrapper, binary: binary).apply(to: inherited, enabled: true)
            env["TERM"] = "dumb"
            return env
        }

        /// A user startup file at `name` (relative to HOME).
        func write(_ name: String, _ text: String) throws {
            let url = home.appending(path: name)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        /// User files that append their tag to `ORDER` (`prefix` + name without the dot), in `directory` under HOME.
        func writeMarkers(in directory: String = "", prefix: String = "") throws {
            for file in [".zshenv", ".zprofile", ".zshrc", ".zlogin"] {
                try write(directory + file, "ORDER+=\" \(prefix)\(file.dropFirst())\"\n")
            }
        }

        func zsh(_ flags: String, _ command: String = report, env: [String: String]? = nil) async throws -> Output {
            let result = try await ProcessRunner().run(
                URL(filePath: "/bin/zsh"), arguments: [flags, command], currentDirectory: home,
                environment: env ?? environment(), timeout: .seconds(20)
            )
            return Output(result: result)
        }
    }

    /// `KEY=value` lines (first `=` splits).
    struct Output {
        let result: CommandResult
        var values: [String: String] {
            var values: [String: String] = [:]
            for line in result.stdout.split(separator: "\n") {
                guard let equals = line.firstIndex(of: "=") else { continue }
                values[String(line[..<equals])] = String(line[line.index(after: equals)...])
            }
            return values
        }
        func path(_ key: String = "PATH") -> [String] {
            (values[key] ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        }
    }

    static let report = #"""
    print -r -- "PATH=$PATH"
    print -r -- "ORDER=${ORDER-}"
    print -r -- "ZDOTDIR=${ZDOTDIR-}"
    print -r -- "USER_ZDOTDIR=${PERCOLATOR_USER_ZDOTDIR-}"
    print -r -- "HISTFILE=${HISTFILE-}"
    """#

    static let kinds: [(flags: String, order: String)] = [
        ("-lc", " zshenv zprofile zlogin"),
        ("-c", " zshenv"),
        ("-lic", " zshenv zprofile zshrc zlogin"),
        ("-ic", " zshenv zshrc"),
    ]

    @Test(.timeLimit(.minutes(1)), arguments: kinds)
    func everyShellKindPutsShimsFirstAndSourcesTheUserFiles(flags: String, order: String) async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.writeMarkers()
        let output = try await rig.zsh(flags)
        #expect(output.result.status == 0)
        #expect(output.path().first == rig.shims.path)
        #expect(output.path().filter { $0 == rig.shims.path }.count == 1)
        #expect(output.values["ORDER"] == order)
        #expect(output.values["ZDOTDIR"] == rig.wrapper.path)
        // No user ZDOTDIR → none exported (zsh uses $HOME, as unwrapped).
        #expect(output.values["USER_ZDOTDIR"] == "")
    }

    @Test(.timeLimit(.minutes(1)))
    func loginShellExitRunsTheUserZlogout() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zlogout", "print -r -- out >> \"$HOME/logout.txt\"\n")
        let log = rig.home.appending(path: "logout.txt")
        // As unwrapped zsh: an interactive login shell's exit reads `.zlogout`, a `-lc` one's doesn't.
        #expect(try await rig.zsh("-lic", "true").result.status == 0)
        #expect((try? String(contentsOf: log, encoding: .utf8)) == "out\n")
        #expect(try await rig.zsh("-lc", "true").result.status == 0)
        #expect((try? String(contentsOf: log, encoding: .utf8)) == "out\n")
    }

    /// Plain assignment and the two "default" forms (which only work if `ZDOTDIR` is unset while `~/.zshenv` runs).
    static let zdotdirForms = [
        "ZDOTDIR=$HOME/.config/zsh",
        ": ${ZDOTDIR:=$HOME/.config/zsh}",
        "[[ -z $ZDOTDIR ]] && export ZDOTDIR=$HOME/.config/zsh",
    ]

    @Test(.timeLimit(.minutes(1)), arguments: zdotdirForms)
    func zdotdirSetByTheUserZshenvIsFollowed(form: String) async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.writeMarkers(prefix: "home-")
        try rig.writeMarkers(in: ".config/zsh/", prefix: "cfg-")
        try rig.write(".zshenv", "ORDER+=\" home-zshenv\"\n\(form)\n")
        let config = rig.home.appending(path: ".config/zsh").path
        let inner = #"/bin/zsh -lic 'print -r -- "INNER=$PATH"; print -r -- "INNER_ORDER=$ORDER"'"#
        let output = try await rig.zsh("-lic", Self.report + "\n" + inner)
        #expect(output.result.status == 0)
        #expect(output.values["ORDER"] == " home-zshenv cfg-zprofile cfg-zshrc cfg-zlogin")
        #expect(output.values["USER_ZDOTDIR"] == config)
        #expect(output.values["ZDOTDIR"] == rig.wrapper.path)
        #expect(output.values["HISTFILE"] == config + "/.zsh_history")
        #expect(output.path().first == rig.shims.path)
        // Nested: `PERCOLATOR_USER_ZDOTDIR` is exported, so it starts from the config dir's `.zshenv` (documented).
        #expect(output.values["INNER_ORDER"] == " cfg-zshenv cfg-zprofile cfg-zshrc cfg-zlogin")
        #expect(output.path("INNER").first == rig.shims.path)
    }

    /// `$0` in a user file is what unwrapped zsh gives it (the shell's, not the file's path).
    @Test(.timeLimit(.minutes(1)))
    func argzeroInUserFilesMatchesUnwrappedZsh() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zshenv", "ZERO_ENV=$0\n")
        try rig.write(".zshrc", "ZERO_RC=$0\n")
        let command = #"print -r -- "ZERO=$ZERO_ENV $ZERO_RC $0"; print -r -- "FA=${options[functionargzero]}""#
        var unwrapped = rig.environment()
        unwrapped["ZDOTDIR"] = nil
        unwrapped["PERCOLATOR_SHIMS_DIR"] = nil
        let plain = try await rig.zsh("-lic", command, env: unwrapped)
        let wrapped = try await rig.zsh("-lic", command)
        #expect(plain.values["ZERO"]?.contains(".zsh") == false)
        #expect(wrapped.values["ZERO"] == plain.values["ZERO"])
        #expect(wrapped.values["FA"] == "on")
    }

    /// Shims turned off: running shells keep `ZDOTDIR` = the wrapper (files kept), without `PERCOLATOR_SHIMS_DIR`. Their
    /// children still start normally and run the user's files; PATH is left to them.
    @Test(.timeLimit(.minutes(1)))
    func wrapperWithoutShimsDirIsAPassThrough() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.writeMarkers()
        try rig.write(".zprofile", "ORDER+=\" zprofile\"\nPATH=/opt/mine:/usr/bin:/bin\n")
        var env = rig.environment()
        env["PERCOLATOR_SHIMS_DIR"] = nil
        let output = try await rig.zsh("-lic", env: env)
        #expect(output.result.status == 0)
        #expect(output.values["ORDER"] == " zshenv zprofile zshrc zlogin")
        #expect(output.path() == ["/opt/mine", "/usr/bin", "/bin"])
        #expect(output.values["HISTFILE"] == rig.home.path + "/.zsh_history")
    }

    @Test(.timeLimit(.minutes(1)))
    func userDeclarationsStayGlobal() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zshenv", "typeset -U path\ntypeset FOO=1\n")
        try rig.write(".zshrc", "typeset BAR=2\ntypeset -a LIST=(a b)\n")
        let output = try await rig.zsh("-lic", #"print -r -- "T=${(t)path}"; print -r -- "FOO=$FOO BAR=$BAR LIST=${#LIST}""#)
        #expect(output.result.status == 0)
        #expect(output.values["T"]?.contains("unique") == true)
        #expect(output.values["FOO"] == "1 BAR=2 LIST=2")
    }

    @Test(.timeLimit(.minutes(1)))
    func interactiveHistoryFileIsTheUsers() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        let output = try await rig.zsh("-ic")
        #expect(output.values["HISTFILE"] == rig.home.path + "/.zsh_history")
        try rig.write(".zshrc", "HISTFILE=$HOME/custom_history\n")
        let custom = try await rig.zsh("-lic")
        #expect(custom.values["HISTFILE"] == rig.home.path + "/custom_history")
    }

    @Test(.timeLimit(.minutes(1)))
    func zprofileResettingPathKeepsShimsFirst() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zprofile", "PATH=/usr/bin:/bin\n")
        let output = try await rig.zsh("-lc")
        #expect(output.path() == [rig.shims.path, "/usr/bin", "/bin"])
    }

    @Test(.timeLimit(.minutes(1)))
    func nestedLoginShellIsWrappedToo() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.writeMarkers()
        try rig.write(".zprofile", "ORDER+=\" zprofile\"\nPATH=/usr/bin:/bin\n")
        let inner = #"/bin/zsh -lc 'print -r -- "INNER=$PATH"; print -r -- "INNER_ORDER=$ORDER"'"#
        let output = try await rig.zsh("-lc", inner)
        #expect(output.result.status == 0)
        #expect(output.path("INNER") == [rig.shims.path, "/usr/bin", "/bin"])
        #expect(output.values["INNER_ORDER"] == " zshenv zprofile zlogin")
    }

    @Test(.timeLimit(.minutes(1)))
    func userWithoutStartupFiles() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        for flags in ["-lic", "-lc", "-c"] {
            let output = try await rig.zsh(flags)
            #expect(output.result.status == 0)
            #expect(!output.result.stderr.contains("xcslot"))
            #expect(output.path().first == rig.shims.path)
            #expect(output.values["ORDER"] == "")
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func shimsDirIsMatchedLiterallyNotAsAPattern() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zprofile", "PATH=\"$PERCOLATOR_SHIMS_DIR:/usr/bin:\(rig.lookalike):$PERCOLATOR_SHIMS_DIR:/bin\"\n")
        let output = try await rig.zsh("-lc")
        #expect(output.path() == [rig.shims.path, "/usr/bin", rig.lookalike, "/bin"])
    }

    @Test(.timeLimit(.minutes(1)))
    func userShellOptionsDoNotBreakTheWrapper() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zshenv", "setopt GLOB_SUBST SH_WORD_SPLIT KSH_ARRAYS NO_UNSET\nPATH=\"/usr/bin:\(rig.lookalike)::/bin\"\n")
        let output = try await rig.zsh("-c", #"print -r -- "PATH=$PATH""#)
        #expect(output.result.status == 0)
        #expect(output.result.stderr.isEmpty)
        #expect(output.path() == [rig.shims.path, "/usr/bin", rig.lookalike, "", "/bin"])
    }

    @Test(.timeLimit(.minutes(1)))
    func userUnsettingZdotdirKeepsChildrenWrapped() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.write(".zshenv", "unset ZDOTDIR\n")
        let output = try await rig.zsh("-c", #"/bin/zsh -c 'print -r -- "ZDOTDIR=$ZDOTDIR"; print -r -- "PATH=$PATH"'"#)
        #expect(output.values["ZDOTDIR"] == rig.wrapper.path)
        #expect(output.path().first == rig.shims.path)
    }

    /// The daemon was started from a Percolator terminal: its inherited `ZDOTDIR` is the wrapper itself.
    @Test(.timeLimit(.minutes(1)))
    func inheritedWrapperZdotdirRecoversTheUsersOne() async throws {
        let rig = try Rig()
        defer { rig.temp.remove() }
        try rig.writeMarkers(in: ".config/zsh/", prefix: "cfg-")
        try rig.write(".zshenv", "ORDER+=\" home-zshenv\"\n")
        let config = rig.home.appending(path: ".config/zsh").path
        let env = rig.environment(["ZDOTDIR": rig.wrapper.path, "PERCOLATOR_USER_ZDOTDIR": config])
        #expect(env["PERCOLATOR_USER_ZDOTDIR"] == config)
        let output = try await rig.zsh("-lic", env: env)
        #expect(output.values["ORDER"] == " cfg-zshenv cfg-zprofile cfg-zshrc cfg-zlogin")
        #expect(output.path().first == rig.shims.path)
    }
}
