# website

Marketing site at `https://butitworks.com/percolator/` (epic #1178). Astro, static output, no template kit, no UI framework. Second non-Swift tree (after `helpers/browser-host`): no Swift lane covers it; lane `--website` (`scripts/affected-packages.sh`: `website/`, `release-notes/`, `scripts/website.sh`).

## Rules

- Build/check: `scripts/website.sh build` (npm ci when needed, `astro build`, any `[WARN]`/warning line fails it, `scripts/check-links.mjs dist`). `dev` = astro dev at `http://localhost:4321/percolator/`. `deploy` = build + `wrangler deploy` (person only: publishes). Node = `.nvmrc` (via `mise exec`; Astro 7 needs ≥ 22.23.4). Deps pinned exact in `package.json` + `package-lock.json`.
- Base `/percolator`, `trailingSlash: 'always'`, `outDir: dist/percolator`: Workers serves an asset at its URL path, so `/percolator/x` = `dist/percolator/x`, and `not_found_handling: 404-page` finds `dist/percolator/404.html`. Never move the outDir back to `dist/` (every URL 404s on the route).
- Internal links only via `url()` (`src/site.ts`): adds the base and the page trailing slash. A raw `/x` link reaches the blog, not this site; the link checker fails it (outside base), a page link without its slash, a missing file, an unknown `#id`, a missing 404 page. Test `scripts/tests/test-website.sh`.
- Styles: plain CSS, tokens in `src/styles/tokens.css` (teal/roast palette from the icon; light default, dark via `prefers-color-scheme`), system fonts (`-apple-system`, `ui-serif` = New York). Text accent = `--accent-text`, filled buttons `--button-bg` (teal-600 on white is 4.1:1). Stylesheets inlined (`inlineStylesheets: 'always'`). `prefers-reduced-motion` honoured globally (`global.css`) AND per animation: a file with `@keyframes` states its reduced-motion end state (the global rule ends infinite/delayed animations at opacity 0). Labels sentence case, never `text-transform: uppercase` (#1178 design). Both rules checked by `scripts/tests/test-website.sh`.
- Home (#1184, `src/components/home/`): Hero (bubbles clipped to the word's height so they never reach the eyebrow), ProductWindow (1280×760 drawn, scaled by `--scale`, set inline before paint; `.step` rows replay once on first view, static without JS or under Reduce Motion), Features, Pocket (iPhone). Window/crops/lock screen are HTML stand-ins coloured by `src/styles/mac-ui.css` (aria-hidden, yet Lighthouse audits their contrast: keep ≥ 4.5:1) until #1185's captures replace them (`<picture>`, light/dark, AVIF/WebP). Copy = shipped behaviour only (e.g. the diff is read-only: no stage/commit claim). Lighthouse ≥ 95 in all four categories.
- Icons: `public/favicon-32.png`, `favicon-192.png`, `mark-64.webp` (nav/notification mark), `apple-touch-icon.png`, `og.png` are committed output of `scripts/render-icons.sh` (Xcode's `ictool` renders `resources/Percolator.icon`, `sips` sizes/pads, `cwebp`). Rerun after the icon changes; never hand-edit.
- Analytics: Cloudflare Web Analytics beacon, cookieless, rendered only when `analyticsToken` (`src/site.ts`, public value) is set.

## Hosting (one-time Cloudflare setup, account of `butitworks.com`, the R2 release bucket's)

`wrangler.jsonc`: assets-only Worker `percolator-website`, route `butitworks.com/percolator*` (zone `butitworks.com`), `workers_dev`/previews off. The deploy's "routes will attempt to serve Assets on a configured path" warning is expected (that is the `dist/percolator` layout).

1. DNS: proxy (orange-cloud) the apex and `www` records that point at GitHub Pages (blog origin). SSL/TLS mode Full (strict) (Pages has a valid cert; Flexible loops redirects).
2. `scripts/website.sh deploy` (wrangler logged in to that account) adds the route.
3. Web Analytics: add site `butitworks.com`, manual JS snippet; paste its token into `analyticsToken`, redeploy.
4. Check: `curl -sI https://butitworks.com/percolator/` 200 (site), `https://butitworks.com/` 200 (blog), `https://butitworks.com/percolator/x` 404 with the site's "Not found" page, `/percolator` 307 → `/percolator/`.
