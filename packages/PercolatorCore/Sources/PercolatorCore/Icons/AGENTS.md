# Icons (daemon): project icon resolution and search (#133), detected name and icon (#902, #1729)

Read `docs/internals/icons.md` before changing candidate ranking, Icon Composer rendering, import, thumbnail cache, `.git/info/exclude` sync, or name and icon detection.

- Single rule sets, reuse never duplicate: `ConfigLoader.checkedIconImage` (`IconImageRules.swift`; `validatedIcon` wraps it), `IconSymbolRule.isValid`, `EmojiRule` (Protocol).
- `ProjectSettings.resolvedIcon` is never persisted (`ProjectSettingsService.resolve`); icon issues logged, no client channel.
- Icon file I/O never follows symlinks and reads regular files only (`O_NOFOLLOW(_ANY)|O_NONBLOCK` + `fstat`; grown file refused); imports write only through an fd of `.percolator` (`mkdirat`/`openat`/`renameat`; symlink there -> `invalidRequest`). Images <=1 MiB.
- `project.iconCandidates|iconImage|importIcon`: project-scoped, no session topic, no trust, remote allowed. `importIcon` never touches settings (client sets `.image(returned)`); passes `protectedNames` (never overwrite/delete git-tracked or Shared icon names; git failure -> every existing icon name protected).
- Detection (`ProjectIdentityDetector`) reads hostile files: size, entry and depth caps, no symlink below the root, nothing run or written, Home and above never searched; no recursive Foundation plist parser (`OpenStepPlist` has a depth limit). `name` of `package.json`, `Cargo.toml`, … is never a source.
- `Project.detected` follows the project folder (`SessionManager.followIdentity`, never a linked worktree); only `StateStore.applyDetection` writes it: nil = not looked for yet; `.name` nil = the person's name (every rename by the person goes through `Project.rename`); `.icon` is kept whatever is set over it (an icon the person set lives in the User layer, so removing that is "back to Automatic"). Icon order: User, Shared, detected, global.
- A new file the detector reads must pass `ProjectIdentityDetector.isSource`, else its changes aren't noticed.
- Folders on disk go by `Project.folderLabel`, never a detected name.
- Thumbnails `IconThumbnailCache`: answer `type` png, `token` = source's; write failure never fails the answer; iOS decodes no SVG so svg/pdf always PNG.
- `SessionManager.syncIconExclude` keeps a User-imported private icon excluded; Reset/symbol keep a left-behind private file excluded.
