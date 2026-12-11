#!/usr/bin/env bash
# Opens "Update CEF to Chromium <version>" (gh's repo: $GH_REPO or the checkout's) when `fetch-cef.sh --check` finds a
# newer stable CEF and no open issue has exactly that title (#1144; run weekly by scripts/deps-check.sh --issues, #715).
# Args go to --check (an override pin, e.g. an old one to try the workflow). Exit 0 up to date, opened or already open;
# 2 the check failed; else gh's. Never creates when the open issues can't be listed.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

status=0
out="$("$here/fetch-cef.sh" --check "$@")" || status=$?
[ -n "$out" ] && printf '%s\n' "$out"
case $status in
  0) exit 0 ;;
  1) ;;
  *) exit 2 ;;
esac
field() { sed -n "s/^$1: //p" <<<"$out"; }
pinned="$(field pinned)" latest="$(field latest)" chromium="$(field chromium)"
minimal="$(field minimal)" client="$(field client)"
title="Update CEF to Chromium $chromium"

# Listed, not searched: the search index lags, a rerun right after a create would miss it.
open="$(gh issue list --state open --limit 1000 --json title --jq '.[].title')"
if grep -Fxq -- "$title" <<<"$open"; then
  echo "already open: $title"
  exit 0
fi

body="$(cat <<EOF
The browser host pins CEF \`$pinned\`; the newest stable macOS arm64 build is \`$latest\` (Chromium $chromium). Chromium ships security fixes about weekly: shipped builds should not lag.

## Bump

1. \`scripts/browser-host/fetch-cef.sh --bump\`: rewrites \`scripts/browser-host/cef/VERSION\` to the newest stable build when run, now \`$latest\`: minimal SHA-1 \`$minimal\`, client \`$client\`. A newer one by then: retitle this issue.
2. \`scripts/browser-host/fetch-cef.sh\`: downloads, verifies the SHA-1, builds the wrapper.
3. \`scripts/test.sh --host\`.
4. Browser checks (\`helpers/browser-host/AGENTS.md\`): the real host via \`tests/drive_host.py\` (swipe navigation included) and the real-host Swift suites, \`RealBrowserHostLaunchTests\` test 1 (net log); regenerate the public suffix data (\`scripts/gen-public-suffix.py\`).
5. A \`FIXED\` release note (\`/ptr:release-note\`): the browser runs Chromium $chromium with its security fixes.

Opened by \`.github/workflows/deps-check.yml\` (#1144/#715).
EOF
)"
gh issue create --title "$title" --body "$body"
