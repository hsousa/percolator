#!/usr/bin/env bash
# Records the stock-CEF fingerprint: loads testpage/fingerprint.html in the
# host, reads window.__fp over CDP, writes out/fingerprint.json.
# Starts the host if it is not running and stops it again only in that case.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

ensure_host
if [ "$started" = 1 ]; then trap '"$here/scripts/run.sh" stop' EXIT; fi
sleep 1

nav_to "file://$here/testpage/fingerprint.html"
sleep 2
json="$(eval_value 'window.__fpReady.then(() => JSON.stringify(window.__fp))' 1)"
printf '%s' "$json" | jq . >"$here/out/fingerprint.json"

echo "wrote $here/out/fingerprint.json"
jq -r '"webdriver:      \(.webdriver)
userAgent:      \(.userAgent)
platform:       \(.platform)
languages:      \(.languages | join(","))
plugins:        \(.pluginsLength)
window.chrome:  \(.windowChrome.present) (\(.windowChrome.type), keys: \(.windowChrome.keys | join(",")))
vendor:         \(.vendor)
cores/memory:   \(.hardwareConcurrency) / \(.deviceMemory)
screen/dpr:     \(.screen.width)x\(.screen.height) / \(.devicePixelRatio)
maxTouchPoints: \(.maxTouchPoints)
timezone:       \(.timezone)
webgl:          \(.webgl.vendor // "none") | \(.webgl.renderer // "none")
userAgentData:  \(.userAgentData | tojson)
canvas hash:    \(.canvasHash)
permissions.notifications: \(.permissionsNotifications), Notification.permission: \(.notificationPermission)"' \
  "$here/out/fingerprint.json"
