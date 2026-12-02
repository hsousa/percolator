#!/usr/bin/env bash
# The marketing site (website/, Astro, static): build, preview, deploy. website/AGENTS.md has the hosting setup.
#
# Usage:
#   scripts/website.sh build    npm ci when needed, astro build (any warning fails it), internal link check over dist/
#   scripts/website.sh dev      astro dev server (http://localhost:4321/percolator/)
#   scripts/website.sh deploy   build, then `wrangler deploy` (Workers static assets, route butitworks.com/percolator*)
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

case "${1:-}" in
  build) build ;;
  dev) install; with_node npx astro dev ;;
  deploy) build; with_node npx wrangler deploy ;;
  *) echo "Usage: scripts/website.sh build|dev|deploy" >&2; exit 2 ;;
esac
