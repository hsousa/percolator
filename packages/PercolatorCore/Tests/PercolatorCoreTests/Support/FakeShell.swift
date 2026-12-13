import Foundation
@testable import PercolatorCore

/// A stand-in login shell for PTY tests: a zsh script that answers a few commands read from the terminal.
/// It ignores the `-l -i` arguments a real shell would get (but prints `-c` arguments as `RUN:`).
///
/// Commands: `echo X`, `printf FORMAT` (escapes like `\033`/`\a` interpreted, no newline added), `size`, `ctty` (`CTTY:yes` if `/dev/tty` opens, else `CTTY:no`), `env NAME`, `pid`, `spew N`, `member` (a `sleep` in the same group, its pid printed),
/// `ask FORMAT` (prints FORMAT like `printf`, then reads what the terminal answers: up to 5 s for the first byte, 0.3 s
/// for each next one; writes it as lowercase hex, empty for none, to `reply`),
/// `holder` (a `sleep` in its own session that keeps the terminal as stdio, so it holds the slave open; its pid in `holder.pid`), `fgjob` (a `perl` in its own group made the terminal's foreground job, as job control would; prints `FG:<pid>`), `exit N`.
struct FakeShell {
    let directory: URL

    var executable: URL { directory.appending(path: "shell") }
    var holderPIDFile: URL { directory.appending(path: "holder.pid") }
    /// What the last `ask` got back, as hex (written whole once the answer is complete).
    var replyFile: URL { directory.appending(path: "reply") }

    /// `ignoreTerm` makes the shell ignore SIGTERM and SIGHUP so only SIGKILL stops it.
    init(directory: URL, ignoreTerm: Bool = false) throws {
        self.directory = directory
        try FakeExecutable.install(Self.script(ignoreTerm: ignoreTerm), at: executable)
    }

    static func script(ignoreTerm: Bool) -> String {
        #"""
        #!/bin/zsh -f
        \#(ignoreTerm ? "trap '' TERM HUP" : "")
        stty -echo
        for arg in "$@"; do [[ $prev == -c ]] && print -r -- "RUN:$arg"; prev=$arg; done
        print -r -- READY
        while IFS= read -r line; do
          case $line in
            'echo '*) print -r -- "${line#echo }" ;;
            'printf '*) printf "${line#printf }" ;;
            size) stty size ;;
            ctty) { : > /dev/tty } 2>/dev/null && print -r CTTY:yes || print -r CTTY:no ;;
            'env '*) print -r -- "${(P)${line#env }}" ;;
            pid) print -r -- $$ ;;
            'spew '*) repeat ${line#spew } print -r -- "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" ;;
            member) sleep 30 </dev/null >/dev/null 2>&1 & print -r -- "MEMBER:$!" ;;
            holder) perl -MPOSIX -e 'POSIX::setsid(); open(my $f, ">", "$ARGV[0]/holder.tmp"); print $f $$; close $f; rename "$ARGV[0]/holder.tmp", "$ARGV[0]/holder.pid"; exec "sleep", "30"' "${0:h}" <&0 >&1 2>&2 & ;;
            fgjob) perl -MPOSIX -e '$SIG{TTOU}="IGNORE"; setpgid(0, 0); tcsetpgrp(0, getpgrp()); $|=1; print "FG:$$\n"; sleep 30' ;;
            'ask '*)
              printf "${line#ask }"; reply=; wait=5
              while IFS= read -r -s -t $wait -k 1 c; do reply+=$c; wait=0.3; done
              print -rn -- "$reply" | od -An -tx1 | tr -d ' \n' > "${0:h}/reply.tmp"; mv "${0:h}/reply.tmp" "${0:h}/reply" ;;
            'exit '*) exit ${line#exit } ;;
          esac
        done
        """#
    }
}
