# Sourced (bash): the lock that serializes everything touching helpers/browser-host/out (build.sh builds it,
# apps/mac/Scripts/embed-browser-host.sh copies from it). A symlink whose target is the holder's pid: `ln -s` is atomic
# and fails when the link exists, and the pid is there from the first instant (no half-made lock to misread).
# Stale (holder pid dead) = removed, then retried. Re-entrant through BROWSER_HOST_LOCK_OWNER: a child build.sh of the
# embed script sees its parent's pid in the link and goes on without taking it again.
#   browser_host_lock <link>     waits (prints once on stderr) until held; releases on EXIT
browser_host_lock() {
  local link=$1 holder waited=0
  if [ -n "${BROWSER_HOST_LOCK_OWNER:-}" ] && [ "$(readlink "$link" 2> /dev/null)" = "$BROWSER_HOST_LOCK_OWNER" ]; then
    return 0
  fi
  mkdir -p "$(dirname "$link")"
  until ln -s "$$" "$link" 2> /dev/null; do
    holder=$(readlink "$link" 2> /dev/null || true)
    if [ -n "$holder" ] && ! kill -0 "$holder" 2> /dev/null; then
      # Only the dead holder's link: another waiter may have replaced it since the readlink.
      [ "$(readlink "$link" 2> /dev/null)" = "$holder" ] && rm -f "$link"
      continue
    fi
    if [ $waited -eq 0 ]; then echo "waiting for the browser host build lock (pid ${holder:-?}): $link" >&2; waited=1; fi
    sleep 0.2
  done
  export BROWSER_HOST_LOCK_OWNER=$$
  # shellcheck disable=SC2064 # the link path is fixed now
  trap "[ \"\$(readlink '$link' 2> /dev/null)\" = $$ ] && rm -f '$link'" EXIT
}
