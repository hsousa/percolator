#!/usr/bin/env bash
# The marketing site (website/, Astro, static): build, preview, deploy. website/AGENTS.md has the hosting setup.
#
# Usage:
#   scripts/website.sh build    npm ci when needed, astro build (any warning fails it), internal link check over dist/
#   scripts/website.sh dev      astro dev server (http://localhost:4321/percolator/)
#   scripts/website.sh deploy   build, then `wrangler deploy` (Workers static assets, route butitworks.com/percolator*)
#   scripts/website.sh lighthouse <url> [--desktop]   Lighthouse scores, headless Chrome that never touches the keychain
#
# Node: website/.nvmrc, through `mise exec` when mise is on PATH, else the node on PATH (refused below the pin's major).
set -euo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
site="$here/../website"
cd "$site"
pin=$(tr -d '[:space:]' < .nvmrc)

with_node() { # with_node <command...>: run under the pinned node
  if command -v mise > /dev/null; then
    mise exec "node@$pin" -- "$@"
  else
    local major
    major=$(node --version 2> /dev/null | sed -E 's/^v([0-9]+).*/\1/') || major=""
    [[ "$major" == "${pin%%.*}" ]] || { echo "website: needs node ${pin} (website/.nvmrc), have ${major:-none}" >&2; exit 1; }
    "$@"
  fi
}

install() { # npm ci when node_modules is missing or older than package-lock.json
  if [[ ! -f node_modules/.package-lock.json || package-lock.json -nt node_modules/.package-lock.json ]]; then
    with_node npm ci --no-audit --no-fund
  fi
}

build() {
  install
  rm -rf dist
  local log
  log=$(mktemp)
  # Zero warnings: astro prints `[WARN]` (or `[warn]`) lines for config, route and asset problems.
  with_node npx astro build 2>&1 | tee "$log"
  local status=${PIPESTATUS[0]}
  if [[ $status -ne 0 ]]; then rm -f "$log"; exit "$status"; fi
  if grep -qiE '\[warn\]|warning' "$log"; then
    echo "website: the build printed warnings (above); fix them" >&2
    rm -f "$log"
    exit 1
  fi
  rm -f "$log"
  with_node node scripts/check-links.mjs dist
}

# Chrome without --use-mock-keychain asks the login keychain for "Chromium Safe Storage" (a password dialog that
# blocks unattended runs and waits for the person). Every headless Chrome launch goes through these flags.
chrome_flags="--headless=new --use-mock-keychain --password-store=basic --no-first-run --no-default-browser-check"

lighthouse() { # lighthouse <url> [--desktop]: prints the four category scores; full JSON in $TMPDIR
  local url=${1:?usage: scripts/website.sh lighthouse <url> [--desktop]} preset=() out
  [[ "${2:-}" == "--desktop" ]] && preset=(--preset=desktop)
  out=$(mktemp -t lighthouse).json
  with_node npx --yes lighthouse@12 "$url" --quiet ${preset[@]+"${preset[@]}"} --chrome-flags="$chrome_flags" \
    --output=json --output-path="$out"
  with_node node -e 'const r=require(process.argv[1]);for(const[k,c]of Object.entries(r.categories))console.log(k,Math.round(c.score*100))' "$out"
  echo "report: $out"
}

case "${1:-}" in
  build) build ;;
  dev) install; with_node npx astro dev ;;
  deploy) build; with_node npx wrangler deploy ;;
  lighthouse) shift; lighthouse "$@" ;;
  *) echo "Usage: scripts/website.sh build|dev|deploy|lighthouse <url> [--desktop]" >&2; exit 2 ;;
esac
