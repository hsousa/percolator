#!/usr/bin/env bash
# Tests scripts/browser-host/fetch-cef.sh --check and scripts/browser-host/cef-update-issue.sh against a fixture CEF
# builds index and a stub gh (#1144). Run: scripts/tests/test-cef-check.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
fetch="$here/../browser-host/fetch-cef.sh"
update="$here/../browser-host/cef-update-issue.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

# Newest stable 158.0.10 sits behind a newer beta and an older 156 branch build listed first; 158.0.9 < 158.0.10
# numerically (a string sort says otherwise). Other platforms are ignored.
cat > "$work/index.json" << 'EOF'
{
  "macosx64": {"versions": [{"cef_version": "199.0.1+gaaaaaaa+chromium-199.0.1.1", "channel": "stable",
    "chromium_version": "199.0.1.1", "files": []}]},
  "macosarm64": {"versions": [
    {"cef_version": "156.0.32+g3d1f4ab+chromium-156.0.8078.109", "channel": "stable",
     "chromium_version": "156.0.8078.109", "files": [{"type": "minimal", "sha1": "m156"}, {"type": "client", "sha1": "c156"}]},
    {"cef_version": "159.0.1+gbbbbbbb+chromium-159.0.8200.1", "channel": "beta",
     "chromium_version": "159.0.8200.1", "files": [{"type": "minimal", "sha1": "mbeta"}]},
    {"cef_version": "158.0.10+g23f1736+chromium-158.0.8127.89", "channel": "stable",
     "chromium_version": "158.0.8127.89", "files": [{"type": "standard", "sha1": "s158"}, {"type": "minimal", "sha1": "m158"},
       {"type": "client", "sha1": "c158"}]},
    {"cef_version": "158.0.9+g8c29be2+chromium-158.0.8127.18", "channel": "stable",
     "chromium_version": "158.0.8127.18", "files": [{"type": "minimal", "sha1": "m1589"}, {"type": "client", "sha1": "c1589"}]}
  ]}
}
EOF
echo '{"macosarm64": {"versions": [{"cef_version": "1.0.0+gx+chromium-1.0.0.0", "channel": "beta", "files": []}]}}' \
  > "$work/no-stable.json"
echo '{"macosarm64": {"versions": [{"cef_version": "200.0.1+gx+chromium-200.0.0.1", "channel": "stable",
  "chromium_version": "200.0.0.1", "files": [{"type": "minimal", "sha1": "m200"}]}]}}' > "$work/no-sha.json"
export PERCOLATOR_CEF_INDEX="file://$work/index.json"
old="156.0.14+g4fa4ab5+chromium-156.0.8078.48"
latest="158.0.10+g23f1736+chromium-158.0.8127.89"

# Older pin: exit 1, newest stable with its SHA-1s.
out=$("$fetch" --check "$old" 2> "$work/err")
check "older pin: exit 1" '[[ $? -eq 1 ]]'
check "older pin: pinned line" '[[ "$out" == *"pinned: $old"* ]]'
check "older pin: latest = newest stable by number" '[[ "$out" == *"latest: $latest"* ]]'
check "older pin: chromium line" '[[ "$out" == *"chromium: 158.0.8127.89"* ]]'
check "older pin: minimal SHA-1" '[[ "$out" == *"minimal: m158"* ]]'
check "older pin: client SHA-1" '[[ "$out" == *"client: c158"* ]]'

# Same branch, lower patch: still newer (9 < 10, not a string compare).
"$fetch" --check "158.0.9+g8c29be2+chromium-158.0.8127.18" > /dev/null 2>&1
check "158.0.9 pin: exit 1" '[[ $? -eq 1 ]]'

# Up to date or ahead: exit 0.
out=$("$fetch" --check "$latest" 2>&1)
check "latest pin: exit 0" '[[ $? -eq 0 ]]'
check "latest pin: still prints both" '[[ "$out" == *"pinned: $latest"* && "$out" == *"latest: $latest"* ]]'
"$fetch" --check "160.0.1+gccccccc+chromium-160.0.1.1" > /dev/null 2>&1
check "pin ahead of the index: exit 0" '[[ $? -eq 0 ]]'

# No argument: the repo's pin (VERSION line 1).
repo_pin=$(grep -v '^#' "$here/../browser-host/cef/VERSION" | sed -n 1p)
out=$("$fetch" --check 2> /dev/null)
check "no argument: pins VERSION line 1" '[[ "$out" == *"pinned: $repo_pin"* ]]'

# Errors: exit 2, never 0 or 1.
PERCOLATOR_CEF_INDEX="file://$work/missing.json" "$fetch" --check "$old" > /dev/null 2>&1
check "unreadable index: exit 2" '[[ $? -eq 2 ]]'
PERCOLATOR_CEF_INDEX="file://$work/no-stable.json" "$fetch" --check "$old" > /dev/null 2>&1
check "no stable build: exit 2" '[[ $? -eq 2 ]]'
"$fetch" --check "not-a-version" > /dev/null 2>&1
check "malformed pin: exit 2" '[[ $? -eq 2 ]]'

# --bump (#715): rewrites the three pin lines of a VERSION copy, comments kept.
printf '# comment one\n# comment two\n%s\nmold\ncold\n' "$old" > "$work/VERSION"
cp "$work/VERSION" "$work/VERSION.orig"
out=$(PERCOLATOR_CEF_VERSION="$work/VERSION" "$fetch" --bump 2>&1)
check "bump: exit 0" '[[ $? -eq 0 ]]'
check "bump: says what it bumped" '[[ "$out" == *"bumped: $old -> $latest"* ]]'
check "bump: lines rewritten, comments kept" \
  '[[ "$(cat "$work/VERSION")" == "$(printf "# comment one\n# comment two\n%s\nm158\nc158" "$latest")" ]]'
cp "$work/VERSION" "$work/VERSION.bumped"
out=$(PERCOLATOR_CEF_VERSION="$work/VERSION" "$fetch" --bump 2>&1)
check "bump at latest: exit 0" '[[ $? -eq 0 ]]'
check "bump at latest: says up to date" '[[ "$out" == *"up to date"* ]]'
check "bump at latest: file unchanged" 'cmp -s "$work/VERSION" "$work/VERSION.bumped"'
cp "$work/VERSION.orig" "$work/VERSION"
PERCOLATOR_CEF_VERSION="$work/VERSION" PERCOLATOR_CEF_INDEX="file://$work/missing.json" "$fetch" --bump > /dev/null 2>&1
check "bump, index unreadable: exit 2" '[[ $? -eq 2 ]]'
check "bump, index unreadable: file unchanged" 'cmp -s "$work/VERSION" "$work/VERSION.orig"'
PERCOLATOR_CEF_VERSION="$work/VERSION" PERCOLATOR_CEF_INDEX="file://$work/no-sha.json" "$fetch" --bump > /dev/null 2>&1
check "bump, latest lacks a SHA-1: exit 2" '[[ $? -eq 2 ]]'
check "bump, latest lacks a SHA-1: file unchanged" 'cmp -s "$work/VERSION" "$work/VERSION.orig"'

# A VERSION without a pin line: an error, never exit 1 ("newer out") with empty fields.
printf '# only comments\n' > "$work/VERSION-empty"
PERCOLATOR_CEF_VERSION="$work/VERSION-empty" "$fetch" --check > /dev/null 2>&1
check "no pin line, --check: exit 2" '[[ $? -eq 2 ]]'
PERCOLATOR_CEF_VERSION="$work/VERSION-empty" "$fetch" --bump > /dev/null 2>&1
check "no pin line, --bump: exit 2" '[[ $? -eq 2 ]]'

# Stub gh: `issue list` prints the open titles, `issue create` records its args and opens the title.
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
echo "$*" >> "$GH_STUB/calls"
case "$1 $2" in
  "issue list") [[ -n "${GH_STUB_FAIL_LIST:-}" ]] && exit 1; cat "$GH_STUB/open" 2> /dev/null ;;
  "issue create")
    shift 2
    while (($#)); do
      case "$1" in --title) echo "$2" >> "$GH_STUB/open"; shift ;; --body) printf '%s' "$2" > "$GH_STUB/body"; shift ;; esac
      shift
    done
    echo "https://github.com/o/r/issues/1" ;;
  *) exit 64 ;;
esac
EOF
chmod +x "$work/bin/gh"
export GH_STUB="$work" PATH="$work/bin:$PATH"
title="Update CEF to Chromium 158.0.8127.89"
creates() { grep -c '^issue create' "$work/calls" 2> /dev/null || true; }

# Old pin, nothing open: exactly one issue, with the ids and the bump steps.
echo "Some other issue" > "$work/open"
out=$("$update" "$old" 2>&1)
check "update: exit 0" '[[ $? -eq 0 ]]'
check "update: one issue created" '[[ "$(creates)" == 1 ]]'
check "update: title" 'grep -Fxq "$title" "$work/open"'
body=$(cat "$work/body" 2> /dev/null)
check "body: pinned id" '[[ "$body" == *"$old"* ]]'
check "body: latest id" '[[ "$body" == *"$latest"* ]]'
check "body: new SHA-1s" '[[ "$body" == *m158* && "$body" == *c158* ]]'
check "body: bump step (#715)" '[[ "$body" == *"scripts/browser-host/fetch-cef.sh --bump"* ]]'
check "body: fetch step" '[[ "$body" == *"scripts/browser-host/fetch-cef.sh\`"* ]]'
check "body: names the deps-check workflow" '[[ "$body" == *".github/workflows/deps-check.yml"* ]]'
check "body: host tests step" '[[ "$body" == *"scripts/test.sh --host"* ]]'
check "body: browser checks step" '[[ "$body" == *"drive_host.py"* ]]'
check "body: FIXED release note step" '[[ "$body" == *FIXED* ]]'

# Second run: the open issue is found, no duplicate.
out=$("$update" "$old" 2>&1)
check "rerun: exit 0" '[[ $? -eq 0 ]]'
check "rerun: no duplicate" '[[ "$(creates)" == 1 ]]'
check "rerun: says it is open" '[[ "$out" == *"already open"* ]]'

# A title that only contains ours is not ours.
rm -f "$work/calls"
echo "$title (follow-up)" > "$work/open"
"$update" "$old" > /dev/null 2>&1
check "prefix title: still creates" '[[ "$(creates)" == 1 ]]'

# Up to date: no gh call at all.
rm -f "$work/calls" "$work/open"
"$update" "$latest" > /dev/null 2>&1
check "up to date: exit 0" '[[ $? -eq 0 ]]'
check "up to date: gh untouched" '[[ ! -e "$work/calls" ]]'

# Check failed: exit 2, nothing created.
PERCOLATOR_CEF_INDEX="file://$work/missing.json" "$update" "$old" > /dev/null 2>&1
check "check error: exit 2" '[[ $? -eq 2 ]]'
check "check error: gh untouched" '[[ ! -e "$work/calls" ]]'

# Listing fails: non-zero, never a blind create.
GH_STUB_FAIL_LIST=1 "$update" "$old" > /dev/null 2>&1
check "list failure: non-zero" '[[ $? -ne 0 ]]'
check "list failure: nothing created" '[[ "$(creates)" == 0 ]]'

((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }
