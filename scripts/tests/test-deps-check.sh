#!/usr/bin/env bash
# Tests scripts/deps-check.sh (#715) against a fixture checkout, file:// tag repos, a fixture CEF index and a stub gh.
# Run: scripts/tests/test-deps-check.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
deps="$here/../deps-check.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t \
  GIT_COMMITTER_EMAIL=t@t

# A tag repo per dependency: file://$work/repos/<Name>.git
repo() { # name tag...
  local dir="$work/repos/$1.git"
  shift
  git init -q "$dir" && git -C "$dir" commit -q --allow-empty -m x
  for t in "$@"; do git -C "$dir" tag "$t"; done
}
repo Foo 1.2.0 1.3.0 1.10.0 2.0.0-beta.1 not-a-version
repo SwiftTerm v1.99.0 v2.0.0
repo Sparkle 2.10.1 2.11.0
repo tree-sitter-swift 0.7.3-with-generated-files 0.7.4 0.8.0 0.7.4-with-generated-files
repo Bar 3.0.0
repo Qux 0.23.0 0.25.0
repo tree-sitter-go 0.23.4 0.25.0
repo ghostty vt-1.0.2 vt-1.1.0 v9.9.9 3.0.0 vt-1.2.0-rc
repo ghostty-major vt-1.1.0 vt-2.0.0
url() { echo "file://$work/repos/$1.git"; }
export PERCOLATOR_GHOSTTY_VT_REMOTE="file://$work/repos/ghostty.git"

# Fixture checkout: two packages (Bar in both: one row), an app project with Sparkle (resolved version) and Bar.
# Every fixture has a libghostty-vt pin, current unless $2 says otherwise.
checkout() { # dir, lines of "<package dir> <Name> <pin>", [libghostty-vt pin]
  local root="$1"
  git init -q "$root"
  mkdir -p "$root/scripts/ghostty-vt"
  printf '# pin\nGHOSTTY_VT_VERSION=%s\nGHOSTTY_VT_COMMIT=abc\n' "${3:-1.1.0}" > "$root/scripts/ghostty-vt/pin"
  shift
  while read -r dir name pin; do
    [[ -n "$dir" ]] || continue
    mkdir -p "$root/$dir"
    printf '        .package(url: "%s", exact: "%s"),\n' "$(url "$name")" "$pin" >> "$root/$dir/Package.swift"
  done <<< "$1"
  git -C "$root" add -A && git -C "$root" commit -q -m fixture
}
root="$work/root"
checkout "$root" "packages/A Foo 1.2.0
packages/A SwiftTerm 1.99.0
packages/A tree-sitter-swift 0.7.3-with-generated-files
packages/A Bar 3.0.0
packages/A Qux 0.23.0
packages/A tree-sitter-go 0.23.4
tools/T Bar 3.0.0
tools/T Gone 1.0.0" 1.0.2
proj="$root/apps/mac/App.xcodeproj"
mkdir -p "$proj/project.xcworkspace/xcshareddata/swiftpm"
cat > "$proj/project.xcproj" << EOF
  "packages": [
    {
      "kind": "remote",
      "repository": "$(url Sparkle)",
      "version": {
        "up-to-next-major-version": "2.10.0",
      },
    }, {
      "kind": "remote",
      "repository": "$(url Bar)",
      "version": {
        "up-to-next-major-version": "3.0.0",
      },
    }, {
      "kind": "local",
      "path": "../../packages/A",
    },
  ],
EOF
cat > "$proj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved" << EOF
{"pins": [{"identity": "sparkle", "location": "$(url Sparkle)", "state": {"version": "2.10.1"}},
  {"identity": "bar", "location": "$(url Bar)", "state": {"version": "3.0.0"}}], "version": 3}
EOF
# An untracked manifest is never read.
mkdir -p "$root/packages/A/.build/checkouts/X"
printf '        .package(url: "%s", exact: "0.0.1"),\n' "$(url Foo)" > "$root/packages/A/.build/checkouts/X/Package.swift"
git -C "$root" add apps && git -C "$root" commit -q -m app

# CEF: index newest stable 158.0.10; VERSION copies pin older (behind) or that one (current).
cat > "$work/index.json" << 'EOF'
{"macosarm64": {"versions": [{"cef_version": "158.0.10+g23f1736+chromium-158.0.8127.89", "channel": "stable",
  "chromium_version": "158.0.8127.89", "files": [{"type": "minimal", "sha1": "m158"}, {"type": "client", "sha1": "c158"}]}]}}
EOF
printf '%s\nm\nc\n' "156.0.14+g4fa4ab5+chromium-156.0.8078.48" > "$work/VERSION-old"
printf '%s\nm158\nc158\n' "158.0.10+g23f1736+chromium-158.0.8127.89" > "$work/VERSION-current"
export PERCOLATOR_CEF_INDEX="file://$work/index.json" PERCOLATOR_CEF_VERSION="$work/VERSION-old"
export PERCOLATOR_DEPS_ROOT="$root"

# Report: every behind row, current ones, the missing repo as an error; errors win the exit code.
out=$("$deps" 2> "$work/err")
status=$?
check "report: exit 2 with an error" '[[ $status -eq 2 ]]'
check "report: numeric latest, prerelease and junk tags skipped" '[[ "$out" == *"Foo 1.2.0 -> 1.10.0"* ]]'
check "report: Foo is minor, not security" '[[ "$(grep "^Foo " <<< "$out")" == "Foo 1.2.0 -> 1.10.0" ]]'
check "report: v-prefixed tag, major, security" '[[ "$out" == *"SwiftTerm 1.99.0 -> 2.0.0 major security"* ]]'
check "report: app-only dep at its resolved version" '[[ "$out" == *"Sparkle 2.10.1 -> 2.11.0 security"* ]]'
check "report: suffixed pin matches only same-suffix tags" \
  '[[ "$out" == *"tree-sitter-swift 0.7.3-with-generated-files -> 0.7.4-with-generated-files"* ]]'
check "report: 0.x minor change is major" '[[ "$out" == *"Qux 0.23.0 -> 0.25.0 major"* ]]'
check "report: current dep once" '[[ "$(grep -c "^Bar 3.0.0 current" <<< "$out")" == 1 ]]'
check "report: CEF behind, security" '[[ "$out" == *"CEF 156.0.14+g4fa4ab5+chromium-156.0.8078.48 -> 158.0.10+g23f1736+chromium-158.0.8127.89 security"* ]]'
check "report: unreachable repo is an error" '[[ "$out" == *"error: Gone"* ]]'
check "report: untracked manifest ignored" '[[ "$out" != *"0.0.1"* ]]'
check "report: held dep says why (#92)" '[[ "$out" == *"tree-sitter-go 0.23.4 -> 0.25.0 held: #92"* ]]'
check "report: libghostty-vt behind, only vt-X.Y.Z tags count" \
  '[[ "$(grep "^libghostty-vt " <<< "$out")" == "libghostty-vt 1.0.2 -> 1.1.0" ]]'

# Behind, no errors: exit 1.
git -C "$root" rm -q -r tools && git -C "$root" commit -q -m "no Gone"
"$deps" > /dev/null 2>&1
check "report: behind only = exit 1" '[[ $? -eq 1 ]]'

# Current: exit 0.
root2="$work/root2"
checkout "$root2" "packages/B Bar 3.0.0
packages/B tree-sitter-go 0.23.4"
PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > /dev/null 2>&1
check "report: all current = exit 0" '[[ $? -eq 0 ]]'

# libghostty-vt: a new major says so; only libghostty-vt behind = exit 1; a missing pin file is an error.
out=$(PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" \
  PERCOLATOR_GHOSTTY_VT_REMOTE="$(url ghostty-major)" "$deps" 2>&1)
status=$?
check "libghostty-vt: behind only = exit 1" '[[ $status -eq 1 ]]'
check "libghostty-vt: major" '[[ "$out" == *"libghostty-vt 1.1.0 -> 2.0.0 major"* ]]'
root8="$work/root8"
checkout "$root8" "packages/B Bar 3.0.0"
git -C "$root8" rm -q scripts/ghostty-vt/pin && git -C "$root8" commit -q -m "no pin"
PERCOLATOR_DEPS_ROOT="$root8" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out8" 2>&1
check "libghostty-vt: no pin = exit 2" '[[ $? -eq 2 ]]'
check "libghostty-vt: no pin named" 'grep -q "error: libghostty-vt: no X.Y.Z GHOSTTY_VT_VERSION" "$work/out8"'

# A remote binary target (url, checksum on the next line) is no package pin; a bare remote url still is an error.
root7="$work/root7"
checkout "$root7" "packages/B Bar 3.0.0"
printf '        .binaryTarget(\n            name: "X",\n            url: "https://example.com/X.zip",\n            checksum: "ab"\n        ),\n' \
  >> "$root7/packages/B/Package.swift"
git -C "$root7" commit -q -am binary
PERCOLATOR_DEPS_ROOT="$root7" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out7" 2>&1
check "binary target: exit 0" '[[ $? -eq 0 ]]'
printf '        .binaryTarget(name: "Y", url: "https://example.com/Y.zip", checksum: "cd"),\n' \
  >> "$root7/packages/B/Package.swift"
git -C "$root7" commit -q -am "one-line binary"
PERCOLATOR_DEPS_ROOT="$root7" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out7" 2>&1
check "one-line binary target: exit 0" '[[ $? -eq 0 ]]'
printf '        url: "https://example.com/Z.zip",\n        path: "z"\n' >> "$root7/packages/B/Package.swift"
git -C "$root7" commit -q -am "bare url"
PERCOLATOR_DEPS_ROOT="$root7" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out7" 2>&1
check "url without checksum: exit 2" '[[ $? -eq 2 ]]'

# A pin that is not X.Y.Z[-suffix]: error.
root3="$work/root3"
checkout "$root3" "packages/B Bar main"
PERCOLATOR_DEPS_ROOT="$root3" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out3" 2>&1
check "report: non-semver pin = exit 2" '[[ $? -eq 2 ]]'
check "report: non-semver pin named" 'grep -q "error: Bar" "$work/out3"'

# No inventory (not a checkout): an error, never "nothing behind".
mkdir -p "$work/not-a-repo"
PERCOLATOR_DEPS_ROOT="$work/not-a-repo" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out4" 2>&1
check "no inventory: exit 2" '[[ $? -eq 2 ]]'
check "no inventory: says so" 'grep -q "error: inventory" "$work/out4"'

# A remote pin the parser can't read (wrapped over lines) is an error, not skipped.
root5="$work/root5"
checkout "$root5" "packages/B Bar 3.0.0"
printf '        .package(\n            url: "%s",\n            exact: "1.0.0"),\n' "$(url Foo)" >> "$root5/packages/B/Package.swift"
git -C "$root5" commit -q -am wrapped
PERCOLATOR_DEPS_ROOT="$root5" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out5" 2>&1
check "unparsed pin: exit 2" '[[ $? -eq 2 ]]'
check "unparsed pin: names the file" 'grep -q "error: packages/B/Package.swift" "$work/out5"'

# An app package missing from its project's Package.resolved: says where it looked.
root6="$work/root6"
checkout "$root6" "packages/B Bar 3.0.0"
mkdir -p "$root6/apps/X.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
printf '      "repository": "%s",\n' "$(url Sparkle)" > "$root6/apps/X.xcodeproj/project.xcproj"
echo '{"pins": []}' > "$root6/apps/X.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
git -C "$root6" add -A && git -C "$root6" commit -q -m app
PERCOLATOR_DEPS_ROOT="$root6" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" > "$work/out6" 2>&1
check "unresolved app package: exit 2" '[[ $? -eq 2 ]]'
check "unresolved app package: names the resolved file" 'grep -q "error: Sparkle: not in apps/X.xcodeproj/.*Package.resolved" "$work/out6"'

# Stub gh: open issues in $GH_STUB/open.json; create/edit/close change it and log each call.
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_STUB/calls"
open="$GH_STUB/open.json"
[[ -f "$open" ]] || echo '[]' > "$open"
arg() { local want="$1"; shift; while (($#)); do [[ "$1" == "$want" ]] && { printf '%s' "$2"; return; }; shift; done; }
case "$1 $2" in
  "api "*)
    [[ "$*" == *dependabot/alerts* ]] || exit 64
    [[ -n "${GH_STUB_FAIL_ALERTS:-}" ]] && exit 1
    [[ -n "${GH_STUB_ALERTS_TOKEN:-}" && "${GH_TOKEN:-}" != "$GH_STUB_ALERTS_TOKEN" ]] && exit 1
    [[ -f "$GH_STUB/alerts.json" ]] || echo '[]' > "$GH_STUB/alerts.json"
    jq -r "$(arg --jq "$@")" "$GH_STUB/alerts.json" ;;
  "pr list")
    [[ -f "$GH_STUB/prs.json" ]] || echo '[]' > "$GH_STUB/prs.json"
    jq -r "$(arg --jq "$@")" "$GH_STUB/prs.json" ;;
  "issue list")
    [[ -n "${GH_STUB_FAIL_LIST:-}" ]] && exit 1
    jq_expr=$(arg --jq "$@")
    if [[ -n "$jq_expr" ]]; then jq -r "$jq_expr" "$open"; else cat "$open"; fi ;;
  "issue create")
    title=$(arg --title "$@"); n=$(( $(jq length "$open") + 100 ))
    arg --body "$@" > "$GH_STUB/body-$n"
    jq --arg t "$title" --argjson n "$n" '. + [{number: $n, title: $t}]' "$open" > "$open.new" && mv "$open.new" "$open"
    echo "https://github.com/o/r/issues/$n" ;;
  "issue edit")
    n="$3"; title=$(arg --title "$@")
    arg --body "$@" > "$GH_STUB/body-$n"
    [[ -n "$title" ]] && jq --arg t "$title" --argjson n "$n" 'map(if .number == $n then .title = $t else . end)' "$open" \
      > "$open.new" && mv "$open.new" "$open"
    true ;;
  "issue close")
    n="$3"; jq --argjson n "$n" 'map(select(.number != $n))' "$open" > "$open.new" && mv "$open.new" "$open" ;;
  *) exit 64 ;;
esac
EOF
chmod +x "$work/bin/gh"
export GH_STUB="$work/gh" PATH="$work/bin:$PATH"
mkdir -p "$GH_STUB"
calls() { [[ -f "$GH_STUB/calls" ]] || { echo 0; return; }; grep -c "^issue $1" "$GH_STUB/calls" || true; }
number() { jq -r --arg t "$1" '.[] | select(.title == $t) | .number' "$GH_STUB/open.json"; }
reset_gh() { rm -rf "$GH_STUB"; mkdir -p "$GH_STUB"; }

# Issues: one per security dep (CEF via cef-update-issue.sh), one rolling issue for the rest.
echo '[{"number": 7, "title": "Some other issue"}, {"number": 8, "title": "Update Sparkle to 3 – migration notes"}]' \
  > "$GH_STUB/open.json"
"$deps" --issues > "$work/out" 2>&1
check "issues: exit 0" '[[ $? -eq 0 ]]'
check "issues: five created" '[[ "$(calls create)" == 5 ]]'
check "issues: SwiftTerm" '[[ -n "$(number "Update SwiftTerm to 2.0.0")" ]]'
check "issues: Sparkle" '[[ -n "$(number "Update Sparkle to 2.11.0")" ]]'
check "issues: CEF" '[[ -n "$(number "Update CEF to Chromium 158.0.8127.89")" ]]'
ghostty=$(number "Update libghostty-vt to 1.1.0")
check "issues: libghostty-vt" '[[ -n "$ghostty" ]]'
ghostty_body=$(cat "$GH_STUB/body-$ghostty")
check "libghostty-vt body: versions and release link" \
  '[[ "$ghostty_body" == *1.0.2* && "$ghostty_body" == *"repos/ghostty/releases/tag/vt-1.1.0"* ]]'
check "libghostty-vt body: manual bump steps" \
  '[[ "$ghostty_body" == *docs/internals/ghostty-vt.md* && "$ghostty_body" == *"build.sh --publish"* ]]'
check "libghostty-vt body: no ADR note on a minor" '[[ "$ghostty_body" != *ADR* ]]'
rolling=$(number "Dependencies behind")
check "issues: rolling" '[[ -n "$rolling" ]]'
sparkle_body=$(cat "$GH_STUB/body-$(number "Update Sparkle to 2.11.0")")
check "security body: versions" '[[ "$sparkle_body" == *2.10.1* && "$sparkle_body" == *2.11.0* ]]'
check "security body: bump command" '[[ "$sparkle_body" == *"scripts/deps-bump.sh sparkle 2.11.0"* ]]'
check "security body: re-check notes" '[[ "$sparkle_body" == *"docs/internals/ci.md"* ]]'
check "security body: release link with the real tag" \
  '[[ "$(cat "$GH_STUB/body-$(number "Update SwiftTerm to 2.0.0")")" == *"/releases/tag/v2.0.0"* ]]'
body=$(cat "$GH_STUB/body-$rolling")
check "rolling: minor rows" '[[ "$body" == *"| Foo | 1.2.0 | 1.10.0 |"* && "$body" == *"| tree-sitter-swift |"* ]]'
check "rolling: major section with Qux" '[[ "$body" == *"## Major"* && "${body#*"## Major"}" == *"| Qux | 0.23.0 | 0.25.0 |"* ]]'
check "rolling: Foo not under Major" '[[ "${body#*"## Major"}" != *Foo* ]]'
check "rolling: no security deps" '[[ "$body" != *Sparkle* && "$body" != *SwiftTerm* && "$body" != *CEF* ]]'
check "rolling: no libghostty-vt" '[[ "$body" != *ghostty* ]]'
check "rolling: no current deps" '[[ "$body" != *"| Bar |"* ]]'
check "rolling: no held deps" '[[ "$body" != *tree-sitter-go* ]]'
check "rolling: bump command" '[[ "$body" == *"scripts/deps-bump.sh"* ]]'

# Rerun: nothing new; the rolling issue's body is rewritten, security ones found open.
"$deps" --issues > "$work/out" 2>&1
check "rerun: exit 0" '[[ $? -eq 0 ]]'
check "rerun: no new issue" '[[ "$(calls create)" == 5 ]]'
check "rerun: libghostty-vt already open" 'grep -q "already open: Update libghostty-vt to 1.1.0" "$work/out"'
check "rerun: rolling body rewritten" '[[ "$(grep -c "^issue edit $rolling" "$GH_STUB/calls")" == 1 ]]'
check "rerun: says already open" 'grep -q "already open: Update Sparkle to 2.11.0" "$work/out"'

# A newer Sparkle: the open "Update Sparkle to …" issue is retitled, not duplicated.
sparkle=$(number "Update Sparkle to 2.11.0")
git -C "$work/repos/Sparkle.git" tag 2.12.0
"$deps" --issues > /dev/null 2>&1
check "newer: no new issue" '[[ "$(calls create)" == 5 ]]'
check "newer: same issue retitled" '[[ "$(number "Update Sparkle to 2.12.0")" == "$sparkle" ]]'
check "newer: body updated" 'grep -q 2.12.0 "$GH_STUB/body-$sparkle"'

# A newer major libghostty-vt: its open issue retitled, the body asks for an ADR.
PERCOLATOR_GHOSTTY_VT_REMOTE="$(url ghostty-major)" "$deps" --issues > /dev/null 2>&1
check "libghostty-vt newer: no new issue" '[[ "$(calls create)" == 5 ]]'
check "libghostty-vt newer: same issue retitled" '[[ "$(number "Update libghostty-vt to 2.0.0")" == "$ghostty" ]]'
check "libghostty-vt major: body asks for an ADR" 'grep -q "new ADR" "$GH_STUB/body-$ghostty"'

# A title that only starts like ours but names another dependency is left alone.
check "other issue untouched" '[[ "$(number "Some other issue")" == 7 ]]'
check "a person's \"Update Sparkle to …\" issue never taken over" \
  '[[ "$(number "Update Sparkle to 3 – migration notes")" == 8 && ! -e "$GH_STUB/body-8" ]]'

# Nothing behind: the rolling issue closes; nothing is created.
before=$(calls create)
PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues > /dev/null 2>&1
check "caught up: exit 0" '[[ $? -eq 0 ]]'
check "caught up: rolling closed" '[[ "$(grep -c "^issue close $rolling" "$GH_STUB/calls")" == 1 ]]'
check "caught up: nothing created" '[[ "$(calls create)" == "$before" ]]'

# Caught up but a lookup failed: never closed, exit 2, the error in the body.
reset_gh
echo '[{"number": 9, "title": "Dependencies behind"}]' > "$GH_STUB/open.json"
PERCOLATOR_DEPS_ROOT="$root3" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues > /dev/null 2>&1
check "error: exit 2" '[[ $? -eq 2 ]]'
check "error: rolling not closed" '[[ "$(calls close)" == 0 ]]'
check "error: listed in the body" 'grep -q "Bar" "$GH_STUB/body-9" && grep -q "## Errors" "$GH_STUB/body-9"'

# Nothing behind and no rolling issue: no gh call besides the listing.
reset_gh
PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues > /dev/null 2>&1
check "quiet: exit 0" '[[ $? -eq 0 ]]'
check "quiet: nothing created, edited or closed" '[[ "$(calls create)$(calls edit)$(calls close)" == 000 ]]'

# Dependabot alerts (#1406): an issue per open alert no open Dependabot PR names; closed once the alert is gone.
alert() { # number package
  printf '{"number": %s, "html_url": "https://github.com/o/r/security/dependabot/%s",
    "dependency": {"package": {"name": "%s", "ecosystem": "npm"}, "manifest_path": "website/package-lock.json",
      "scope": "development", "relationship": "transitive"},
    "security_advisory": {"severity": "medium", "summary": "bad selectors"},
    "security_vulnerability": {"vulnerable_version_range": "< 8.1.0", "first_patched_version": null}}' "$1" "$1" "$2"
}
reset_gh
echo "[$(alert 4 css-what), $(alert 5 ws), $(alert 6 lodash.merge)]" > "$GH_STUB/alerts.json"
echo '[{"title": "chore(deps): bump ws from 8.18.0 to 8.23.0 in /website"},
  {"title": "chore(deps): bump lodash from 4.17.20 to 4.17.21"}]' > "$GH_STUB/prs.json"
echo '[{"number": 3, "title": "Fix Dependabot alert #2: old-pkg"}, {"number": 4, "title": "Fix Dependabot alerts in general"}]' \
  > "$GH_STUB/open.json"
GH_TOKEN=run-token PERCOLATOR_ALERTS_TOKEN=alerts-token GH_STUB_ALERTS_TOKEN=alerts-token \
  PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues > "$work/out" 2>&1
check "alerts: exit 0, listed with PERCOLATOR_ALERTS_TOKEN" '[[ $? -eq 0 ]]'
alert4=$(number "Fix Dependabot alert #4: css-what")
check "alerts: issue for an alert with no PR" '[[ -n "$alert4" ]]'
check "alerts: none when a Dependabot PR names the package" '[[ -z "$(number "Fix Dependabot alert #5: ws")" ]]'
check "alerts: a PR for another package (prefix) does not count" '[[ -n "$(number "Fix Dependabot alert #6: lodash.merge")" ]]'
check "alerts: body has the advisory and the link" \
  'grep -q "bad selectors" "$GH_STUB/body-$alert4" && grep -q "security/dependabot/4" "$GH_STUB/body-$alert4"'
check "alerts: a missing patched version reads unknown" 'grep -q "first patched: .unknown." "$GH_STUB/body-$alert4"'
check "alerts: the issue of a gone alert closed" '[[ "$(grep -c "^issue close 3 " "$GH_STUB/calls")" == 1 ]]'
check "alerts: a person's similar title untouched" '[[ "$(number "Fix Dependabot alerts in general")" == 4 ]]'
PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues > "$work/out" 2>&1
check "alerts rerun: no duplicate" '[[ "$(calls create)" == 2 ]]'
check "alerts rerun: says already open" 'grep -q "already open: Fix Dependabot alert #4: css-what" "$work/out"'
echo "[$(alert 6 lodash.merge)]" > "$GH_STUB/alerts.json"
PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues > /dev/null 2>&1
check "alerts fixed: its issue closed" '[[ -z "$(number "Fix Dependabot alert #4: css-what")" ]]'
check "alerts fixed: the still-open one stays" '[[ -n "$(number "Fix Dependabot alert #6: lodash.merge")" ]]'
GH_STUB_FAIL_ALERTS=1 PERCOLATOR_DEPS_ROOT="$root2" PERCOLATOR_CEF_VERSION="$work/VERSION-current" "$deps" --issues \
  > "$work/out" 2>&1
check "alerts unlistable: exit 2" '[[ $? -eq 2 ]]'
check "alerts unlistable: says so" 'grep -q "error: Dependabot alerts: cannot list them" "$work/out"'
check "alerts unlistable: nothing closed" '[[ -n "$(number "Fix Dependabot alert #6: lodash.merge")" ]]'

# Listing fails: non-zero, never a blind create.
reset_gh
GH_STUB_FAIL_LIST=1 "$deps" --issues > /dev/null 2>&1
check "list failure: non-zero" '[[ $? -ne 0 ]]'
check "list failure: nothing created" '[[ "$(calls create)" == 0 ]]'

((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }
