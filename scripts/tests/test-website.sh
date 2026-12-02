#!/usr/bin/env bash
# Tests for website/scripts/check-links.mjs (scripts/website.sh build's internal link check) on fixture dist trees.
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

[[ $failures -eq 0 ]] || { echo "$failures failure(s)"; exit 1; }
echo "all passed"
