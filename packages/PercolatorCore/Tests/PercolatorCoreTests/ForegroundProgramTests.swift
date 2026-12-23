import Foundation
import Testing
import PercolatorProtocol
@testable import PercolatorCore

/// What a terminal's foreground process is reported as (#1392): most specific name first, launchers unwrapped, only
/// names (never other arguments).
@Suite(.timeLimit(.minutes(1))) struct ForegroundProgramTests {
    private func names(_ executable: String, _ arguments: [String]) -> [String]? {
        ForegroundProgram.names(executable: executable, arguments: arguments)
    }

    @Test func aShellAtItsPromptIsNoProgram() {
        #expect(names("/bin/zsh", ["-zsh"]) == nil)
        #expect(names("/bin/zsh", ["zsh", "-l", "-i"]) == nil)
        #expect(names("/opt/homebrew/bin/fish", ["fish"]) == nil)
    }

    @Test func aPlainProgramIsItsInvokedName() {
        #expect(names("/opt/homebrew/bin/nvim", ["nvim", "README.md"]) == ["nvim"])
        #expect(names("/usr/bin/git", ["git", "log", "--secret-token=abc"]) == ["git"])
        // A versioned native install: the name it was invoked by, not the file's.
        #expect(names("/Users/x/.local/share/claude/versions/2.0.30", ["claude", "--resume"]) == ["claude"])
        // No usable argv[0]: the executable's name.
        #expect(names("/usr/bin/git", []) == ["git"])
        #expect(names("/usr/bin/git", ["-"]) == ["git"])
    }

    @Test func aShellRunningAScriptIsTheScriptThenTheShell() {
        #expect(names("/bin/bash", ["bash", "deploy.sh"]) == ["deploy.sh", "bash"])
        #expect(names("/bin/bash", ["/bin/bash", "-e", "-o", "pipefail", "./scripts/deploy.sh", "--prod"]) == ["deploy.sh", "bash"])
        #expect(names("/bin/zsh", ["zsh", "-c", "npm run dev && echo done"]) == ["npm", "zsh"])
        #expect(names("/bin/sh", ["sh", "-c", "FOO=1 BAR=2 make build"]) == ["make", "sh"])
        #expect(names("/bin/sh", ["sh", "-c", ""]) == ["sh"])
    }

    @Test func interpretersReportTheirScriptOrModule() {
        #expect(names("/opt/python/bin/python3.12", ["python3", "-m", "pytest", "-x"]) == ["pytest", "python"])
        #expect(names("/opt/python/bin/python3.12", ["python3.12", "-W", "ignore", "manage.py", "runserver"]) == ["manage.py", "python"])
        #expect(names("/opt/python/bin/python3", ["python3"]) == ["python"])
        #expect(names("/opt/python/bin/python3", ["python3", "-c", "print(1)"]) == ["python"])
        #expect(names("/opt/python/bin/python3", ["python3", "-m", "http.server"]) == ["http.server", "python"])
        #expect(names("/usr/local/bin/node", ["node", "/usr/local/bin/claude", "--resume"]) == ["claude", "node"])
        #expect(names("/usr/local/bin/node", ["node", "--require", "ts-node/register", "server.ts"]) == ["server.ts", "node"])
        #expect(names("/usr/bin/perl", ["perl", "-MPOSIX", "-e", "sleep 30"]) == ["perl"])
        // macOS's perl re-executes itself under its versioned name.
        #expect(names("/usr/bin/perl5.34", ["/usr/bin/perl5.34", "-MPOSIX", "-e", "sleep 30"]) == ["perl"])
        #expect(names("/opt/homebrew/bin/ruby3.3", ["ruby3.3", "x.rb"]) == ["x.rb", "ruby"])
        #expect(names("/opt/homebrew/bin/perlbrew", ["perlbrew"]) == ["perlbrew"])
        #expect(names("/opt/homebrew/bin/bun", ["bun", "run", "dev.ts"]) == ["dev.ts", "bun"])
        #expect(names("/opt/homebrew/bin/deno", ["deno", "run", "-A", "main.ts"]) == ["main.ts", "deno"])
        #expect(names("/usr/bin/ruby", ["ruby", "bin/rails", "server"]) == ["rails", "ruby"])
    }

    @Test func launchersAreUnwrapped() {
        #expect(names("/usr/bin/env", ["env", "FOO=1", "-i", "nvim", "x"]) == ["nvim"])
        #expect(names("/usr/bin/env", ["env"]) == ["env"])
        #expect(names("/usr/local/bin/npx", ["npx", "-y", "vite@5.1.0"]) == ["vite", "npx"])
        #expect(names("/usr/local/bin/npx", ["npx", "@anthropic-ai/claude-code"]) == ["claude", "npx"])
        #expect(names("/usr/local/bin/npm", ["npm", "exec", "--", "eslint", "."]) == ["eslint", "npm"])
        #expect(names("/usr/local/bin/npm", ["npm", "run", "dev"]) == ["npm"])
        #expect(names("/usr/local/bin/pnpm", ["pnpm", "dlx", "create-vite"]) == ["create-vite", "pnpm"])
        #expect(names("/opt/homebrew/bin/bunx", ["bunx", "prettier"]) == ["prettier", "bunx"])
        // A node script launched through node: the launcher is unwrapped too.
        #expect(names("/usr/local/bin/node", ["node", "/usr/local/lib/node_modules/npm/bin/npx-cli.js", "vite"]) == ["npx-cli.js", "node"])
    }

    @Test func aliasesNameTheProgramClientsKnow() {
        #expect(names("/usr/local/bin/node", ["node", "/usr/local/bin/claude-code"]) == ["claude", "node"])
        #expect(names("/x/claude-code", ["claude-code"]) == ["claude"])
    }

    /// #1393: npm sets its process title to its command line, which replaces argv[0] and blanks the rest.
    @Test func aRewrittenTitleIsReadAsACommandLineNeverReportedWhole() {
        let node = "/opt/node/bin/node"
        #expect(names(node, ["npm run dev", "", "", ""]) == ["npm"])
        #expect(names(node, ["npm run deploy --token=s3cr3t", "", "", ""]) == ["npm"])
        #expect(names(node, ["npm exec vite@5 --port 80", "", ""]) == ["vite", "npm"])
        #expect(names(node, ["next-server (v15.1.0)"]) == ["next-server"])
        #expect(names("/opt/homebrew/bin/nginx", ["nginx: master process nginx", ""]) == ["nginx"])
        #expect(names("/opt/x/tool", ["/opt/x/tool --password hunter2", ""]) == ["tool"])
        // A name that really has a space.
        #expect(names("/Applications/My App/My Tool", ["/Applications/My App/My Tool"]) == ["My Tool"])
        #expect(names("/Applications/My App/My Tool", ["My Tool"]) == ["My Tool"])
    }

    /// #1393: names only a wrapper gives: macOS framework Pythons re-execute `Python.app`, `brew` and `gcloud` a script.
    @Test func wrappedProgramsKeepTheNameTheyAreKnownBy() {
        let python = "/Library/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
        #expect(names(python, [python]) == ["python"])
        #expect(names(python, [python, "-m", "pytest"]) == ["pytest", "python"])
        #expect(names(python, [python, "manage.py", "runserver"]) == ["manage.py", "python"])
        #expect(names("/bin/bash", ["/bin/bash", "-p", "/opt/homebrew/Library/Homebrew/brew.sh", "upgrade"]) == ["brew", "bash"])
        #expect(names("/opt/ruby/bin/ruby", ["ruby", "-W1", "/opt/homebrew/Library/Homebrew/brew.rb", "upgrade"]) == ["brew", "ruby"])
        #expect(names(python, [python, "-S", "/x/lib/gcloud.py", "info"]) == ["gcloud", "python"])
    }

    /// #1393: another user's process (`sudo`, `top`: setuid root) hides its arguments, not its path. launchd is one.
    @Test func anotherUsersProcessIsNamedByItsPath() {
        #expect(ForegroundProgram.read(group: 1) == ["launchd"])
    }

    @Test func hostileNamesAreCleanedAndBounded() {
        #expect(names("/bin/bash", ["bash", "evil\u{202E}\u{07}.sh"]) == ["evil.sh", "bash"])
        let long = String(repeating: "a", count: 1_000)
        #expect(names("/bin/bash", ["bash", long]) == [String(repeating: "a", count: TerminalProgram.maxLength), "bash"])
        #expect(names("", []) == nil)
        #expect(names("/bin/\u{07}", ["\u{07}"]) == nil)
    }

    @Test func aScriptsOwnArgumentsAreNeverReported() {
        #expect(names("/bin/bash", ["bash", "deploy.sh", "-c", "s3cr3t-token"]) == ["deploy.sh", "bash"])
        #expect(names("/bin/sh", ["sh", "build.sh", "-clean", "out"]) == ["build.sh", "sh"])
        #expect(names("/bin/bash", ["bash", "--", "run.sh", "-c", "x"]) == ["run.sh", "bash"])
        #expect(names("/bin/zsh", ["zsh", "-lc", "make"]) == ["make", "zsh"])
    }

    @Test func optionValuesAndAddressesAreNeverReported() {
        #expect(names("/usr/local/bin/npx", ["npx", "--registry", "https://user:tok@host", "vite"]) == ["vite", "npx"])
        #expect(names("/usr/local/bin/npx", ["npx", "https://user:tok@host/x.tgz"]) == ["npx"])
        #expect(names("/usr/local/bin/npx", ["npx", "github:user/repo"]) == ["npx"])
        #expect(names("/usr/local/bin/npx", ["npx", "user/repo"]) == ["npx"])
        #expect(names("/usr/local/bin/npx", ["npx", "-c", "eslint ."]) == ["npx"])
        #expect(names("/opt/homebrew/bin/uvx", ["uvx", "--from", "git+https://x", "ruff"]) == ["ruff", "uvx"])
        #expect(names("/bin/bash", ["bash", "-O", "extglob", "s.sh"]) == ["s.sh", "bash"])
        #expect(names("/usr/bin/php", ["php", "-S", "localhost:8000", "-t", "public"]) == ["php"])
        #expect(names("/usr/bin/php", ["php", "localhost:8000"]) == ["php"])
        #expect(names("/opt/homebrew/bin/deno", ["deno", "run", "--config", "deno.json", "main.ts"]) == ["main.ts", "deno"])
        #expect(names("/bin/sh", ["sh", "-c", "TOKEN=x user:pw@host"]) == ["sh"])
        #expect(names("/opt/python/bin/python3", ["python3", "-m", "x=y"]) == ["python"])
    }

    @Test func bunAndDenoSubcommandsAreNotScripts() {
        #expect(names("/opt/homebrew/bin/deno", ["deno", "task", "dev"]) == ["deno"])
        #expect(names("/opt/homebrew/bin/bun", ["bun", "test"]) == ["bun"])
        #expect(names("/opt/homebrew/bin/bun", ["bun", "install"]) == ["bun"])
        #expect(names("/opt/homebrew/bin/bun", ["bun", "x", "vite@5"]) == ["vite", "bun"])
        #expect(names("/opt/homebrew/bin/bun", ["bun", "x"]) == ["bun"])
        #expect(names("/opt/homebrew/bin/bun", ["bun", "server.ts"]) == ["server.ts", "bun"])
        #expect(names("/opt/homebrew/bin/deno", ["deno", "serve", "app.ts"]) == ["app.ts", "deno"])
    }

    @Test func otherShellsAtTheirPromptAreNoProgram() {
        #expect(names("/opt/homebrew/bin/nu", ["nu", "-l", "-i"]) == nil)
        #expect(names("/usr/local/bin/pwsh", ["-pwsh"]) == nil)
    }

    /// `KERN_PROCARGS2`: argc, the path, NUL padding, then argc arguments; the environment after them is never read.
    @Test func processArgumentsAreParsedToArgcAndNoFurther() {
        func buffer(argc: Int32, _ parts: [String]) -> [UInt8] {
            withUnsafeBytes(of: argc) { Array($0) } + parts.flatMap { Array($0.utf8) + [0] }
        }
        // An empty argument is kept: the environment never shifts into argv.
        let parsed = ForegroundProgram.parseArguments(buffer(argc: 2, ["/usr/local/bin/npx", "", "", "npx", "", "NPM_TOKEN=abc"]))
        #expect(parsed?.0 == "/usr/local/bin/npx")
        #expect(parsed?.1 == ["npx", ""])
        let many = ForegroundProgram.parseArguments(buffer(argc: 40, ["/x"] + (0..<40).map(String.init)))
        #expect(many?.1.count == 16)
        #expect(ForegroundProgram.parseArguments(buffer(argc: 1, [""])) == nil)
        #expect(ForegroundProgram.parseArguments([1, 0]) == nil)
        // Truncated: what's there.
        #expect(ForegroundProgram.parseArguments(buffer(argc: 3, ["/x", "a"]))?.1 == ["a"])
    }

    /// A forked subshell leading the group (`{ make; say done } | tee log`) names nothing: the next member is read, in
    /// pid order, up to 8; unreadable ones are skipped.
    @Test func aSubshellLeaderGivesWayToTheNextMember() {
        let argv: [pid_t: (String, [String])] = [
            10: ("/bin/zsh", ["-zsh"]), 12: ("/usr/bin/tee", ["tee", "log"]), 11: ("/usr/bin/make", ["make"]),
        ]
        #expect(ForegroundProgram.read(group: 10, members: { _ in [12, 10, 11, 13] }, arguments: { argv[$0] }) == ["make"])
        #expect(ForegroundProgram.read(group: 10, members: { _ in [13] }, arguments: { argv[$0] }) == nil)
        // The leader gone: the lowest readable member.
        #expect(ForegroundProgram.read(group: 9, members: { _ in [13, 12] }, arguments: { argv[$0] }) == ["tee"])
        // Only the first 8 are looked at.
        let many = Array(20...40).map(pid_t.init)
        #expect(ForegroundProgram.read(group: 1, members: { _ in many }, arguments: { $0 == 40 ? ("/x/vim", ["vim"]) : nil }) == nil)
        #expect(ForegroundProgram.read(group: 1, members: { _ in many }, arguments: { $0 == 26 ? ("/x/vim", ["vim"]) : nil }) == ["vim"])
    }

    @Test func aLiveProcessIsReadFromItsArguments() async throws {
        let pid = try TestSpawn.spawn(["/bin/sleep", "30"])
        // argv[0] is the path it was spawned by: its basename names it.
        #expect(ForegroundProgram.read(group: pid) == ["sleep"])
        kill(pid, SIGKILL)
        _ = await reapChild(pid)
    }

    @Test func aGoneGroupReadsNil() {
        // Past macOS's highest pid (99998): never a process.
        #expect(ForegroundProgram.read(group: 99_999) == nil)
    }
}
