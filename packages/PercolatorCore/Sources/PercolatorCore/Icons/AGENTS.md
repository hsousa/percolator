# Icons (daemon): project icon resolution and search (#133)

Read `docs/internals/icons.md` before changing candidate ranking, Icon Composer rendering, import, thumbnail cache, or `.git/info/exclude` sync.

- Single rule sets, reuse never duplicate: `ConfigLoader.checkedIconImage` (`IconImageRules.swift`; `validatedIcon` wraps it), `IconSymbolRule.isValid`, `EmojiRule` (Protocol).
- `ProjectSettings.resolvedIcon` is never persisted (`ProjectSettingsService.resolve`); icon issues logged, no client channel.
- Icon file I/O never follows symlinks and reads regular files only (`O_NOFOLLOW(_ANY)|O_NONBLOCK` + `fstat`; grown file refused); imports write only through an fd of `.percolator` (`mkdirat`/`openat`/`renameat`; symlink there -> `invalidRequest`). Images <=1 MiB.
- `project.iconCandidates|iconImage|importIcon`: project-scoped, no session topic, no trust, remote allowed. `importIcon` never touches settings (client sets `.image(returned)`); passes `protectedNames` (never overwrite/delete git-tracked or Shared icon names; git failure -> every existing icon name protected).
- Thumbnails `IconThumbnailCache`: answer `type` png, `token` = source's; write failure never fails the answer; iOS decodes no SVG so svg/pdf always PNG.
- `SessionManager.syncIconExclude` keeps a User-imported private icon excluded; Reset/symbol keep a left-behind private file excluded.
