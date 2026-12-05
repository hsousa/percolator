# 0041. Beta track: prerelease tags, a second baked feed, promotion

- Status: Accepted
- Issue: #1274

## Context

Every release bumps `YY.N` and reaches everyone: a public GitHub Release marked latest (the Mac's feed and
`Percolator.dmg` redirect to `/releases/latest/download/`), a Sparkle item, a website deploy, and the TestFlight `Public`
group. Testers can't get several builds of an upcoming version without each becoming a public release. Installed Mac
builds keep the feed URL they were built with forever, so any feed a build bakes can never stop answering. iOS requires
a numeric `CFBundleShortVersionString`. The protocol window (ADR 0036) protects stable users of the other app with a
90-day rule because TestFlight builds expire.

## Decision

A beta is a prerelease of the next version: tags `mac/<YY.N>-beta.<k>` / `ios/<YY.N>-beta.<k>`, made by a release
commit on `main` (`chore: release Percolator <v> beta <k> for …`) that sets `MARKETING_VERSION` to the plain `YY.N`
and snapshots the notes in `release-notes/<app>/beta/<v>-beta.<k>.md` (every pending fragment, plus a "New in beta k"
section against beta k-1) without consuming fragments. The build number stays the commit count. Only the appcast's
`shortVersionString` ("26.3 beta 2"), the GitHub/TestFlight titles and the notes say "beta": the app itself shows
`26.3 (build N)`, so a beta's signed build is exactly what a final can ship.

Mac: the GitHub Release is a prerelease, never latest, no website deploy. Opted-in installs (Settings "Get beta
updates", off by default) switch Sparkle's feed with `feedURLString(for:)` to a second baked URL,
`https://percolator.updates.butitworks.com/beta/appcast.xml`: the redirect Worker sends it to the `appcast.xml` of the
newest `mac/*` release, prereleases included (GitHub API, cached ~5 min), so beta users move to the final when it ships
and never downgrade when they opt out. Delta sources = the newest stable release below, then the newest others, prereleases included (3 in all).
iOS: betas go to a new external TestFlight group `Beta` (public link, Beta App Review); `Public` gets only finals.

A final is either a fresh build or a **promotion** of the newest beta of that version (`--promote` / `--no-promote`,
`/ptr:release` asks): tag `<app>/<YY.N>` on the beta's commit, reuse its verified assets (Mac: regenerate the stable
appcast item from the same zip; iOS: add the same TestFlight build to `Public`, no upload). Its notes compile only the
fragment lines present at the beta tag. Betas pass every gate a final does; in the protocol window's 90-day rule only
stable tags count as the other app having shipped a version.

Rejected: `sparkle:channel` items in the stable feed (each beta would rewrite the latest stable release's published
appcast asset); a rolling prerelease whose appcast every release overwrites (a permanent odd release, mutated asset);
tagging betas off `main` (build numbers collide with the next commit on main); a baked beta flag in the app (makes
promotion impossible); betas skipping CI; betas satisfying the 90-day rule (stable users of the other app never had them).

## Consequences

- `https://percolator.updates.butitworks.com/beta/appcast.xml` is baked into every build from the first one with the
  toggle: the Worker must answer it forever, as for `appcast.xml`.
- Release tooling must treat `-beta.<k>` tags as non-numeric everywhere a stable version is computed (next version,
  "greater than every tag", the window's "shipped" tags) and include them where any published Mac release counts
  (delta sources, the beta feed, a promotion's source).
- A promoted final's tag points at the beta's commit; the notes commit that consumes its fragments follows on `main`
  untagged.
- `release-notes/<app>/` holds only `<version>.md` files the website reads; beta snapshots live in its `beta/` folder.
