#!/usr/bin/env bash
# Tests for website/scripts/check-links.mjs (scripts/website.sh build's internal link check) on fixture dist trees,
# and the design rules over website/src.
# Needs node on PATH (any version the checker's plain ESM runs on). Run: scripts/tests/test-website.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
checker="$here/../../website/scripts/check-links.mjs"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

check() {
  if [[ $2 -eq 0 ]]; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); sed 's/^/     | /' "$work/out"; fi
}

# site <name>: a fresh dist with a home, a page and a 404, every link valid; prints its dir.
site() {
  local d="$work/$1"
  mkdir -p "$d/percolator/support"
  cat > "$d/percolator/index.html" << 'EOF'
<html><head><link rel="icon" href="/percolator/favicon.png"><link rel="stylesheet" href="/percolator/_astro/a.css"></head>
<body><a href="/percolator/support/">Support</a> <a href="/percolator/#features">Features</a> <section id="features"></section>
<a href="https://example.com/x">ext</a> <a href="mailto:a@b.c">mail</a> <a href="#features">frag</a>
<script src="https://static.cloudflareinsights.com/beacon.min.js"></script></body></html>
EOF
  echo '<html><body><a href="/percolator/">Home</a> <a href="../">Up</a></body></html>' > "$d/percolator/support/index.html"
  echo '<html><body><a href="/percolator/">Home</a></body></html>' > "$d/percolator/404.html"
  mkdir -p "$d/percolator/_astro"; touch "$d/percolator/favicon.png" "$d/percolator/_astro/a.css"
  echo "$d"
}
run() { node "$checker" "$1" > "$work/out" 2>&1; rc=$?; }
expect_fail() { # expect_fail <description> <dist> <text the report must name>
  run "$2"
  [[ $rc -eq 1 ]] && grep -qF -- "$3" "$work/out"
  check "$1" $?
}

d=$(site ok); run "$d"
[[ $rc -eq 0 ]] && grep -q '^3 pages' "$work/out"; check "valid site passes and counts its pages" $?

d=$(site missing-page)
echo '<a href="/percolator/nope/">x</a>' >> "$d/percolator/index.html"
expect_fail "a link to a missing page fails" "$d" "/percolator/nope/"

d=$(site missing-asset)
rm "$d/percolator/favicon.png"
expect_fail "a missing asset (link/src) fails" "$d" "/percolator/favicon.png"

d=$(site outside-base)
echo '<a href="/blog/">x</a>' >> "$d/percolator/support/index.html"
expect_fail "an internal link outside the base fails (it would hit the blog, not the site)" "$d" "/blog/"

d=$(site no-slash)
echo '<a href="/percolator/support">x</a>' >> "$d/percolator/index.html"
expect_fail "a page link without its trailing slash fails (trailingSlash: always)" "$d" "/percolator/support"

d=$(site bad-fragment)
echo '<a href="/percolator/support/#nope">x</a>' >> "$d/percolator/index.html"
expect_fail "a fragment with no matching id fails" "$d" "#nope"

d=$(site bad-relative)
echo '<a href="../../x/">x</a>' >> "$d/percolator/support/index.html"
expect_fail "a relative link is resolved against its page" "$d" "/x/"

d=$(site no-404)
rm "$d/percolator/404.html"
expect_fail "a dist without 404.html fails (not_found_handling: 404-page)" "$d" "404.html"

node "$checker" "$work/does-not-exist" > "$work/out" 2>&1
[[ $? -eq 2 ]]; check "a missing dist exits 2" $?

# Design rules over website/src (#1178, #1184): no all-caps labels (sentence case, never `text-transform: uppercase`),
# and every file that animates (`@keyframes`) also says what happens under `prefers-reduced-motion`.
design_rules() { # design_rules <src dir>: prints each violation, returns 1 if any
  local bad=0 file
  if grep -rlE 'text-transform:[[:space:]]*uppercase' "$1"; then bad=1; fi
  while IFS= read -r file; do
    grep -q 'prefers-reduced-motion' "$file" || { echo "$file: @keyframes without a prefers-reduced-motion rule"; bad=1; }
  done < <(grep -rl '@keyframes' "$1")
  return $bad
}

design_rules "$here/../../website/src" > "$work/out" 2>&1
check "website/src keeps the design rules (no uppercase labels, reduced motion beside every animation)" $?

mkdir -p "$work/rules-caps" "$work/rules-motion"
printf '.eyebrow { font-family: ui-monospace; text-transform: uppercase; }\n' > "$work/rules-caps/a.css"
design_rules "$work/rules-caps" > "$work/out" 2>&1
[[ $? -eq 1 ]] && grep -q 'a.css' "$work/out"; check "an uppercase label fails the design rules" $?
printf '<style>@keyframes rise { to { opacity: 1 } }</style>\n' > "$work/rules-motion/b.astro"
design_rules "$work/rules-motion" > "$work/out" 2>&1
[[ $? -eq 1 ]] && grep -q 'b.astro' "$work/out"; check "an animation without a reduced-motion rule fails the design rules" $?
# website/scripts/release-notes.mjs (#1181): the release notes page and the download caption, from read.sh's public text.
website="$here/../../website"
notes() { # notes <root> <platform>: the module's JSON for a fixture root, run from website/ as astro is
  (cd "$website" && PERCOLATOR_RELEASE_ROOT="$1" node scripts/release-notes.mjs "$2") > "$work/out" 2>&1; rc=$?
}
notes_root() { # notes_root <name>: a fixture repo root with the platform list; prints its dir
  local r="$work/$1"; mkdir -p "$r/release-notes/mac"; printf 'mac\nios\n' > "$r/release-notes/platforms"; echo "$r"
}
json() { node -e 'const j = JSON.parse(require("fs").readFileSync(0, "utf8")); console.log(eval(process.argv[1]))' "$1" < "$work/out"; }

r=$(notes_root notes)
printf '## NEW\n- Browser tabs (#255)\n- Run `xcslot` <fast> (#264, #265)\n\n## FIXED\n- Crash on launch (#12)\n\n## INTERNAL\n- Rework (#99)\n' > "$r/release-notes/mac/27.1.md"
printf '## FIXED\n- A patch fix (#300)\n' > "$r/release-notes/mac/27.1.1.md"
printf '## NEW\n- Ten (#310)\n' > "$r/release-notes/mac/27.10.md"
printf '## NEW\n- Nine (#309)\n' > "$r/release-notes/mac/27.9.md"
printf '## INTERNAL\n- Only internal (#400)\n' > "$r/release-notes/mac/26.3.md"
notes "$r" mac
[[ $rc -eq 0 ]]; check "every compiled notes file renders" $?
[[ "$(json 'j.releases.map(r => r.version).join(" ")')" == "27.10 27.9 27.1.1 27.1 26.3" ]]
check "versions are newest first, compared numerically" $?
[[ "$(json 'j.latest')" == "27.10" ]]; check "the latest version is the highest compiled one" $?
[[ "$(json 'JSON.stringify(j.releases[3].sections)')" == '[{"title":"New","items":["Browser tabs","Run `xcslot` <fast>"]},{"title":"Fixed","items":["Crash on launch"]}]' ]]
check "a version's sections are the public text: New and Fixed, no INTERNAL, no issue refs" $?
[[ "$(json 'j.releases[4].sections.length')" == 0 ]]; check "an INTERNAL-only version has no public sections" $?
out=$(cd "$website" && node --input-type=module -e 'import { inlineHTML } from "./scripts/release-notes.mjs"; console.log(inlineHTML("Run `a<b>` & \"x\" <i>"))')
[[ "$out" == 'Run <code>a&lt;b&gt;</code> &amp; &quot;x&quot; &lt;i&gt;' ]]; check "note text is escaped, code spans kept" $?

r=$(notes_root empty); notes "$r" mac
[[ $rc -eq 0 && "$(json 'j.latest')" == null && "$(json 'j.releases.length')" == 0 ]]; check "no compiled notes: no latest, no releases" $?
notes "$r" ios
[[ $rc -eq 0 && "$(json 'j.releases.length')" == 0 ]]; check "a platform with no notes folder has no releases" $?

r=$(notes_root badline)
printf '## NEW\nnot a bullet\n' > "$r/release-notes/mac/27.1.md"
notes "$r" mac
[[ $rc -eq 1 ]] && grep -q 'not a bullet' "$work/out"; check "a notes file whose public text doesn't parse fails, naming the line" $?

r=$(notes_root badname)
printf '## NEW\n- x\n' > "$r/release-notes/mac/latest.md"
notes "$r" mac
[[ $rc -eq 1 ]] && grep -q 'latest.md' "$work/out"; check "a notes file not named <version>.md fails" $?

r=$(notes_root badplatform); rm "$r/release-notes/platforms"; printf '## NEW\n- x\n' > "$r/release-notes/mac/27.1.md"
notes "$r" mac
[[ $rc -eq 1 ]] && grep -q 'read.sh mac 27.1 failed' "$work/out"; check "a read.sh failure fails the render, naming the version" $?

# website/scripts/repo-facts.mjs (#1231): the numbers the site states, counted from the checkout, never typed.
facts() { (cd "$website" && node --input-type=module -e "import * as f from './scripts/repo-facts.mjs'; console.log(JSON.stringify(eval(process.argv[1])))" "$1") > "$work/out" 2>&1; rc=$?; }
facts 'f.atLeast(19928)'; [[ $rc -eq 0 && "$(cat "$work/out")" == '"19,000+"' ]]; check "a big count rounds down to a floor with a plus" $?
facts 'f.atLeast(38)'; [[ $rc -eq 0 && "$(cat "$work/out")" == '"38"' ]]; check "a small count is exact" $?
facts 'f.repoFacts()'
[[ $rc -eq 0 && "$(json 'j.adrCount === j.adrs.length && j.adrCount > 30')" == true \
  && "$(json 'j.mcpTools.includes("browser_open") && j.mcpTools.includes("session_create")')" == true \
  && "$(json 'j.tests > 10000 && j.protocolVersion > 100')" == true ]]
check "repo facts read the checkout: ADRs, MCP tools, tests, protocol version" $?

[[ $failures -eq 0 ]] || { echo "$failures failure(s)"; exit 1; }
echo "all passed"
