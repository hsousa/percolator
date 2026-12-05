# website

Marketing site `https://butitworks.com/percolator/` (epic #1178). Astro, static, no template kit, no UI framework. Non-Swift tree: lane `--website` (`scripts/affected-packages.sh`). Read `docs/internals/website.md` before changing home sections, captures, styles, hosting, release-notes page or tooling.

- Build/check: `scripts/website.sh build` (warnings fail; link checker). `deploy` is person only (publishes). Deps pinned exact in `package.json` + `package-lock.json`.
- Base `/percolator`, `trailingSlash: 'always'`, `outDir: dist/percolator`: never move outDir back to `dist/` (every URL 404s).
- Internal links only via `url()` (`src/site.ts`); a raw `/x` reaches the root site. Test `scripts/tests/test-website.sh`.
- Styles: plain CSS tokens in `src/styles/tokens.css`; text accent `--accent-text`, filled buttons `--ink`, never teal-600 under text (4.1:1); standard `backdrop-filter` written after the `-webkit-` one; a file with `@keyframes` states its reduced-motion end state; labels sentence case, no `text-transform: uppercase`.
- Section headers use global `.eyebrow`/`.section-title`/`.section-sub`, actions `.button`: never restyle per component.
- Nothing on the site that needs hand upkeep (no roadmap, no separate "under the hood" page).
- Numbers about the code (tests, ADRs, MCP tool names, protocol version) only from `scripts/repo-facts.mjs` at build time, never typed. Symbols: `Symbols.astro` sprite (Lucide; never SF Symbols).
- Every product picture is a real capture via `Capture.astro`; never a `transform`/scale on one; `width` <= native point size (source px / 2); never upscale. Sources `src/assets/captures/*` and `public/` icons are generated (`scripts/capture-marketing.sh`, `scripts/render-icons.sh`): never hand-edit. Overlays only explain, never invent UI the app lacks; an app-UI capture sits where the app draws it. Copy = shipped behaviour only (e.g. the diff is read-only).
- Release notes: `scripts/release-notes.mjs` = the only reader of `release-notes/<platform>/*.md`.
- Lighthouse >= 95 in all four categories, only via `scripts/website.sh lighthouse`; any headless Chrome needs `--use-mock-keychain --password-store=basic`.
- Analytics token `analyticsToken` in `src/site.ts` (public); Worker route `butitworks.com/percolator*`; apex DNS must stay proxied.
