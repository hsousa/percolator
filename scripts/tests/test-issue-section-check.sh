#!/usr/bin/env bash
# Tests scripts/issue-section-check.sh (#1708): helpers/issue-section/tests/live_check.swift against the saved pages from a
# local server, and what is filed against a stub gh. Nothing is asked of GitHub. Run: scripts/tests/test-issue-section-check.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
section="$here/../../helpers/issue-section"
script="$here/../issue-section-check.sh"
work=$(mktemp -d)
server=""
trap '[[ -z "$server" ]] || { kill "$server"; wait "$server"; } 2> /dev/null; rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

# The first folder of the address says what is wrong with the page; its issue is always widgets#42.
cat > "$work/server.py" << 'EOF_PY'
import http.server, pathlib, sys
pages = pathlib.Path(sys.argv[1])
class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def reply(self, status, body="", headers=()):
        self.send_response(status)
        for name, value in (("Content-Type", "text/html; charset=utf-8"), *headers): self.send_header(name, value)
        self.end_headers()
        self.wfile.write(body.encode())
    def do_GET(self):
        path = self.path.split("?")[0]
        kind = path.split("/")[1]
        if kind == "down": return self.reply(503)
        if kind == "login": return self.reply(200, "<h1>Sign in</h1>")
        if kind == "private": return self.reply(302, headers=[("Location", "/login")])
        if kind == "missing.js": return self.reply(404)
        if kind == "data": return self.reply(503)
        page = (pages / ("project.html" if kind == "orgs" else "issue.html")).read_text()
        if kind != "idle": page = page.replace("<react-app ", '<react-app class="loaded" ')
        if kind == "renamed": page = page.replace("issue-viewer-metadata-pane", "renamed")
        if kind == "iconless": page = page.replace('aria-label="Copy link"', "")
        if kind == "partial": page = page.replace("sticky-sidebar", "x").replace("issue-viewer-metadata-pane", "x") + '<script src="/missing.js"></script>'
        if kind == "untold": page += "<script>fetch('/data')</script>"
        if kind == "unfed": page = page.replace("issue-viewer-metadata-pane", "x") + "<script>fetch('/data')</script>"
        self.reply(200, page)
server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
print(server.server_address[1], flush=True)
server.serve_forever()
EOF_PY
mkfifo "$work/port"
python3 -I "$work/server.py" "$section/tests/pages" > "$work/port" &
server=$!
read -r port < "$work/port"
at="http://127.0.0.1:$port"

swiftc -swift-version 6 -warnings-as-errors "$here/../../helpers/issue-section/tests/live_check.swift" -o "$work/live_check"
check "live_check.swift builds without warnings" '[[ $? -eq 0 ]]'
live() { # kinds of issue page...
  local kind views=()
  for kind in "$@"; do views+=("$kind=$at/$kind/widgets/issues/42"); done
  "$work/live_check" "$section" 2 3 "${views[@]}"
}
out=$(live good renamed iconless idle down private partial unfed untold; "$work/live_check" "$section" 1 3 \
  "panel=$at/orgs/acme/projects/3?pane=issue&itemId=1&issue=good%7Cwidgets%7C42" "closed=$at/orgs/acme/projects/3" "offline=http://127.0.0.1:1/a/b/issues/42")
echo "$out"
has() { grep -qE "^$1$" <<< "$out"; }
check "an issue's page" 'has "good: found"'
check "a project's side panel" 'has "panel: found"'
check "no sidebar mark: missed" 'has "renamed: missed: no place in the sidebar"'
check "no Copy link in the header: missed" 'has "iconless: missed: no place in the header of a narrow page"'
check "an app that never says it is loaded: missed" 'has "idle: missed: the page never says it is ready"'
check "an address without an issue: missed" 'has "closed: missed: the address names no issue"'
check "HTTP 503: unreachable" 'has "down: unreachable: HTTP 503"'
check "sent to sign in: unreachable" 'has "private: unreachable: sent to /login"'
check "a script that did not load: unreachable" 'has "partial: unreachable: did not load .*/missing.js"'
check "data that did not load: unreachable" 'has "unfed: unreachable: HTTP 503 for /data"'
check "a place found although other data did not load" 'has "untold: found"'
check "nobody listening: unreachable" 'has "offline: unreachable: .+"'
"$work/live_check" "$section" 1 3 > /dev/null
check "no view: usage" '[[ $? -eq 64 ]]'

# The script around it, with a check that prints $work/verdicts and a gh that logs its calls.
mkdir -p "$work/bin"
cat > "$work/bin/check" << EOF_CHECK
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$work/asked"
cat "$work/verdicts"
exit \$(cat "$work/check-exit")
EOF_CHECK
cat > "$work/bin/gh" << EOF_GH
#!/usr/bin/env bash
[[ ! -f "$work/gh-down" ]] || exit 1
if [[ "\$2" == list ]]; then jq -r "\${@: -1}" "$work/open.json"; else printf '%s\n' "\$@" >> "$work/filed"; fi
EOF_GH
chmod +x "$work/bin/check" "$work/bin/gh"
export PATH="$work/bin:$PATH" PERCOLATOR_SECTION_LIVE_CHECK="$work/bin/check"
title="Percolator section: place not found on GitHub's live pages"
file() { # verdicts [flag] [check's exit]
  printf '%b' "$1" > "$work/verdicts"
  echo "${3:-0}" > "$work/check-exit"
  rm -f "$work/filed"
  out=$("$script" ${2:+"$2"} 2>&1)
  status=$?
  filed=$(cat "$work/filed" 2> /dev/null)
}
echo '[{"number": 7, "title": "Percolator section: another thing"}]' > "$work/open.json"
both="Issue page: found\nProject side panel: found\n"
miss="Issue page: found\nProject side panel: missed: no place in the sidebar\n"

file "$both" --issues
check "both found: exit 0, nothing filed" '[[ $status -eq 0 && -z "$filed" ]]'
check "asks for the two views" '[[ $(grep -c "=https://github.com/" "$work/asked") -eq 2 ]]'
file "$miss"
check "a miss without --issues: exit 1, nothing filed" '[[ $status -eq 1 && -z "$filed" ]]'
file "$miss" --issues
check "a miss: opens one issue" '[[ $status -eq 0 && $(grep -cx create <<< "$filed") -eq 1 && "$filed" == *"$title"* ]]'
check "a miss: says which view failed" '[[ "$filed" == *"- Project side panel: missed: no place in the sidebar"* ]]'
echo "[{\"number\": 9, \"title\": \"$title\"}]" > "$work/open.json"
file "$miss" --issues
check "a miss with the issue open: updates it" '[[ $status -eq 0 && "$filed" == *edit*9*"Project side panel: missed"* && $(grep -cx create <<< "$filed") -eq 0 ]]'
file "$both" --issues
check "found again: the open issue is left alone" '[[ $status -eq 0 && -z "$filed" ]]'
file "Issue page: unreachable: HTTP 503\nProject side panel: found\n" --issues
check "unreachable: exit 2, nothing filed" '[[ $status -eq 2 && -z "$filed" ]]'
file "Issue page: unreachable: HTTP 503\nProject side panel: missed: x\n" --issues
check "unreachable and missed: filed, exit 2" '[[ $status -eq 2 && "$filed" == *"missed: x"* ]]'
file "Issue page: found\ntimed out\n" --issues 1
check "a check that broke: exit 2, nothing filed" '[[ $status -eq 2 && -z "$filed" ]]'
touch "$work/gh-down"
file "$miss" --issues
check "open issues can't be listed: exit 2, nothing filed" '[[ $status -eq 2 && -z "$filed" ]]'
"$script" --nope > /dev/null 2>&1
check "unknown argument: usage" '[[ $? -eq 64 ]]'

echo "$failures failures"
[[ $failures -eq 0 ]]
