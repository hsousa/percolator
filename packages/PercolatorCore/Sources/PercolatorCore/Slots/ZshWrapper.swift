import Foundation

/// The daemon's zsh startup wrapper (`<home>/xcslot/zsh`, `ZDOTDIR` of every agent/terminal launch while the shims are on):
/// each startup file sources the user's own one, then puts `$PERCOLATOR_SHIMS_DIR` back first on PATH (`/etc/zprofile`'s
/// `path_helper` and user files reorder it). Pure rendering + env rules here; file I/O in `install`. Never removed: running
/// shells keep `ZDOTDIR` pointing here, and without `PERCOLATOR_SHIMS_DIR` the files are pass-throughs.
enum ZshWrapper {
    static let marker = "# percolator-zdotdir v1"
    /// Every file zsh reads from `$ZDOTDIR` (`.zlogout` too: a login shell's exit must still run the user's).
    static let files = [".zshenv", ".zprofile", ".zshrc", ".zlogin", ".zlogout"]
    static let shimsKey = "PERCOLATOR_SHIMS_DIR"
    static let userKey = "PERCOLATOR_USER_ZDOTDIR"

    /// Inline at top level (a user file sourced inside a function would make its `typeset`/`local` function-local).
    /// Robust to user options set by the sourced file: quoted expansions (`SH_WORD_SPLIT`), `${…-}` (`NO_UNSET`),
    /// `${path[@]}` (`KSH_ARRAYS`), `${(b)…}` (the dir is a literal, not a pattern, even under `GLOB_SUBST`), `if` (not `&&`).
    /// `export ZDOTDIR` re-exports even when a user file unset it, so child zsh processes stay wrapped.
    /// No user value → `ZDOTDIR` unset while the user's file runs (as unwrapped), so `: ${ZDOTDIR:=…}` defaults still apply.
    /// `FUNCTION_ARGZERO` off around `source`: `$0` in a user file is the shell's, as when zsh reads it itself.
    static func render(_ file: String) -> String {
        let history = file == ".zshrc"
            ? #"if [[ ${HISTFILE-} == "$__percolator_zdotdir/.zsh_history" ]]; then HISTFILE=${ZDOTDIR:-$HOME}/.zsh_history; fi"# + "\n"
            : ""
        return """
        \(marker): Percolator's zsh startup wrapper (xcslot shims first on PATH). A pass-through without PERCOLATOR_SHIMS_DIR.
        __percolator_zdotdir=$ZDOTDIR
        if [[ -n ${PERCOLATOR_USER_ZDOTDIR-} ]]; then ZDOTDIR=$PERCOLATOR_USER_ZDOTDIR; else unset ZDOTDIR; fi
        \(history)if [[ -r ${ZDOTDIR:-$HOME}/\(file) ]]; then
          __percolator_argzero=${options[functionargzero]}
          unsetopt function_argzero
          source -- "${ZDOTDIR:-$HOME}/\(file)"
          if [[ $__percolator_argzero == on ]]; then setopt function_argzero; fi
          unset __percolator_argzero
        fi
        if [[ -n ${ZDOTDIR-} && $ZDOTDIR != "$__percolator_zdotdir" ]]; then export PERCOLATOR_USER_ZDOTDIR=$ZDOTDIR; fi
        export ZDOTDIR=$__percolator_zdotdir
        unset __percolator_zdotdir
        if [[ -n ${PERCOLATOR_SHIMS_DIR-} ]]; then path=("$PERCOLATOR_SHIMS_DIR" "${(@)path[@]:#${~${(b)PERCOLATOR_SHIMS_DIR}}}"); fi

        """
    }

    /// Writes every wrapper file (temp + rename, only when the bytes differ; overwrites: the dir is daemon-owned).
    static func install(into directory: URL) throws {
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        for file in files {
            let url = directory.appending(path: file)
            let bytes = Data(render(file).utf8)
            if (try? Data(contentsOf: url)) == bytes { continue }
            let temp = directory.appending(path: "\(file).\(UUID().uuidString).tmp")
            do {
                try bytes.write(to: temp)
                guard rename(temp.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            } catch {
                try? fileManager.removeItem(at: temp)
                throw error
            }
        }
    }

    /// A regular file (not a symlink) whose first line starts with the marker.
    static func isWrapperFile(_ url: URL) -> Bool {
        guard ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType) == .typeRegular,
              let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let prefix = (try? handle.read(upToCount: marker.utf8.count)) ?? Data()
        return prefix == Data(marker.utf8)
    }

    /// Any Percolator wrapper dir (this daemon's, or another home's: Debug vs Release), so a user value never points at one
    /// (a wrapper sourcing a wrapper would recurse): own dir, a path ending in `/xcslot/zsh` (even when its files are gone:
    /// a dead home's wrapper), or a dir whose `.zshenv` carries the marker.
    static func isWrapper(_ directory: String, own: String) -> Bool {
        var trimmed = directory
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
        return trimmed == own || trimmed.hasSuffix("/xcslot/zsh")
            || isWrapperFile(URL(filePath: trimmed).appending(path: ".zshenv"))
    }

    /// The user's own `ZDOTDIR`: an inherited one that is not a wrapper, else an inherited `PERCOLATOR_USER_ZDOTDIR` (the
    /// daemon was started from a Percolator terminal) that is not one, else nil (= `$HOME`).
    static func userZdotdir(in environment: [String: String], own: String) -> String? {
        for key in ["ZDOTDIR", userKey] {
            if let value = environment[key], !value.isEmpty, !isWrapper(value, own: own) { return value }
        }
        return nil
    }

    /// Active: `ZDOTDIR` = the wrapper, the shims dir and the user's `ZDOTDIR` for the wrapper files.
    static func activating(_ environment: [String: String], wrapper: String, shims: String) -> [String: String] {
        var copy = environment
        copy[userKey] = userZdotdir(in: environment, own: wrapper)
        copy["ZDOTDIR"] = wrapper
        copy[shimsKey] = shims
        return copy
    }

    /// Inactive: none of the three set; an inherited wrapper `ZDOTDIR` gives way to the user's own (or is removed).
    static func deactivating(_ environment: [String: String], wrapper: String) -> [String: String] {
        var copy = environment
        if let inherited = environment["ZDOTDIR"], isWrapper(inherited, own: wrapper) {
            copy["ZDOTDIR"] = userZdotdir(in: environment, own: wrapper)
        }
        copy[userKey] = nil
        copy[shimsKey] = nil
        return copy
    }
}
