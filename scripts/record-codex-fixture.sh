#!/bin/zsh
# Record real `codex app-server` runs as test fixtures (needs a Codex login; spends a few cents of tokens) and
# regenerate the committed JSON schema of the tested version.
#
# Usage:
#   scripts/record-codex-fixture.sh schema            regenerate Fixtures/codex/schema/ and VERSION
#   scripts/record-codex-fixture.sh SCENARIO...       record these scenarios (or `all`)
#
# Scenarios: turn, name, approval-accept, approval-decline, mcp-approval-accept, mcp-approval-decline, interrupt, resume, catalog, plan, user-input, auth-failure
#
# Environment: CODEX_MODEL (default: the server's default) and CODEX_EFFORT (default: low; the `turn` scenario uses medium so reasoning streams) pick the model.
# Only the stable surface is used: stdio, no `experimentalApi`, clientInfo.name = percolator.
# Output: packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/codex/NAME.jsonl, one JSON object per line,
# `{"dir":"out","msg":…}` for what the client sent and `{"dir":"in","msg":…}` for what the server sent (stdout lines
# that are not JSON are kept as `{"dir":"in","raw":…}`), scrubbed of the recording directory, the home directory,
# the login name and the account's email and ids, and without the user's own hook, MCP-server and config-warning
# notifications.
set -euo pipefail
root=${0:A:h:h}
fixtures="$root/packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/codex"
timeout_s=240

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

next_id=0
raw=""
# The turn id of the latest turn/started and the thread id of the latest thread/start answer.
turn_id="" thread_id=""
decision=accept        # answer to approval requests
answer_inputs=1        # answer item/tool/requestUserInput with each question's first option
interrupt_on=""        # item type whose item/started triggers turn/interrupt
interrupted=0
effort=low
server_args=()
CODEX_PID=""

log() { print -r -- "$1" >> "$raw"; }

# Record and send one client message.
send() {
  log "$(jq -cn --argjson m "$1" '{dir:"out",msg:$m}')"
  print -r -- "$1" >&$wfd
}

notify() { # method [params-json]
  send "$(jq -cn --arg m "$1" --argjson p "${2:-null}" 'if $p == null then {method:$m} else {method:$m,params:$p} end')"
}

# Send a request and remember its id in $last_id.
request() { # method params-json
  next_id=$((next_id + 1))
  last_id=$next_id
  send "$(jq -cn --argjson i $last_id --arg m "$1" --argjson p "${2:-{\}}" '{id:$i,method:$m,params:$p}')"
}

# Handle one server line: record it and react to server requests and trigger events.
react() { # line
  local line=$1 method id
  if print -r -- "$line" | jq -e . >/dev/null 2>&1; then
    log "$(print -r -- "$line" | jq -c '{dir:"in",msg:.}')"
  else
    log "$(jq -cn --arg r "$line" '{dir:"in",raw:$r}')"
    return
  fi
  method=$(print -r -- "$line" | jq -r '.method // ""')
  id=$(print -r -- "$line" | jq -c '.id // empty')
  if [[ -n $method && -n $id ]]; then
    # A server-to-client request.
    case $method in
      item/commandExecution/requestApproval|item/fileChange/requestApproval)
        send "$(jq -cn --argjson i "$id" --arg d "$decision" '{id:$i,result:{decision:$d}}')" ;;
      mcpServer/elicitation/request)
        if [[ $decision == accept ]]; then
          send "$(jq -cn --argjson i "$id" '{id:$i,result:{action:"accept",content:{}}}')"
        else
          send "$(jq -cn --argjson i "$id" '{id:$i,result:{action:"decline"}}')"
        fi ;;
      item/tool/requestUserInput)
        send "$(print -r -- "$line" | jq -c --argjson a $answer_inputs '
          {id:.id,result:{answers:(.params.questions | map({key:.id,value:{answers:[(.options[0].label // "ok")]}}) | from_entries)}}')" ;;
      *)
        send "$(jq -cn --argjson i "$id" --arg m "$method" '{id:$i,error:{code:-32601,message:("Percolator does not handle " + $m)}}')" ;;
    esac
    return
  fi
  case $method in
    turn/started) turn_id=$(print -r -- "$line" | jq -r '.params.turn.id') ;;
    item/started)
      if [[ -n $interrupt_on && $interrupted == 0 ]] \
         && [[ $(print -r -- "$line" | jq -r '.params.item.type') == $interrupt_on ]]; then
        interrupted=1
        request turn/interrupt "$(jq -cn --arg t "$thread_id" --arg u "$turn_id" '{threadId:$t,turnId:$u}')"
      fi ;;
  esac
}

# Read server lines until `jq -e FILTER` is true for one (or the process ends / times out).
pump() { # jq-filter
  local line
  while read -r -t $timeout_s line <&$rfd; do
    react "$line"
    if print -r -- "$line" | jq -e "$1" >/dev/null 2>&1; then return 0; fi
  done
  print -u2 "timed out or app-server ended waiting for: $1"
  return 1
}

# Send a request and read until its response; the response is left in $response.
call() { # method params-json
  request "$@"
  local id=$last_id line
  while read -r -t $timeout_s line <&$rfd; do
    react "$line"
    if print -r -- "$line" | jq -e --argjson i $id '.id == $i and (has("method") | not)' >/dev/null 2>&1; then
      response=$line
      return 0
    fi
  done
  print -u2 "no response to $1"
  return 1
}

open_server() { # codex-home
  raw="$current_out.tmp"
  [[ -f $raw ]] || : > "$raw"
  rm -f "$work/to" "$work/from"
  mkfifo "$work/to" "$work/from"
  CODEX_HOME="$1" codex app-server "${server_args[@]}" --listen stdio:// <"$work/to" >"$work/from" 2>>"$work/stderr" &
  CODEX_PID=$!
  exec {wfd}>"$work/to" {rfd}<"$work/from"
  call initialize '{"clientInfo":{"name":"percolator","title":"Percolator","version":"0.0.0-recorder"}}'
  notify initialized
}

close_server() {
  exec {wfd}>&- 2>/dev/null || true
  sleep 1
  kill $CODEX_PID 2>/dev/null || true
  wait $CODEX_PID 2>/dev/null || true
  exec {rfd}<&- 2>/dev/null || true
}

start_thread() { # sandbox-mode approval-policy
  call thread/start "$(jq -cn --arg c "$cwd" --arg s "$1" --arg a "$2" --arg m "${CODEX_MODEL:-}" \
    '{cwd:$c,sandbox:$s,approvalPolicy:$a,approvalsReviewer:"user"} + (if $m == "" then {} else {model:$m} end)')"
  thread_id=$(print -r -- "$response" | jq -r '.result.thread.id')
}

sandbox_policy() { # mode -> SandboxPolicy
  case $1 in
    read-only) print -r -- '{"type":"readOnly"}' ;;
    workspace-write) print -r -- '{"type":"workspaceWrite"}' ;;
    *) print -r -- '{"type":"dangerFullAccess"}' ;;
  esac
}

run_turn() { # prompt sandbox-mode approval-policy
  call turn/start "$(jq -cn --arg t "$thread_id" --arg p "$1" --arg e "${CODEX_EFFORT:-$effort}" --arg m "${CODEX_MODEL:-}" \
    --arg a "$3" --argjson s "$(sandbox_policy $2)" \
    '{threadId:$t,input:[{type:"text",text:$p}],effort:$e,summary:"auto",approvalPolicy:$a,approvalsReviewer:"user",sandboxPolicy:$s}
     + (if $m == "" then {} else {model:$m} end)')"
  pump '.method == "turn/completed"'
}

scenario_turn() {
  effort=medium   # low effort streams no reasoning item
  open_server "$codex_home"
  start_thread workspace-write never
  run_turn 'Run `ls -la` in the shell, then use apply_patch to create notes.txt containing the word hello, then answer in one short sentence.' workspace-write never
}

scenario_name() {
  # Session auto-naming (#305): tool-less ephemeral thread, system prompt as baseInstructions, JSON answer via outputSchema.
  # Texts mirror NamingPrompt.system / NamingPrompt.user(task:instructions: nil).
  local system user model schema
  system='You name coding sessions. Reply with only a JSON object {"title": ..., "branch": ...}. No tools, no explanation.'
  user=$(cat <<'PROMPT'
Name this coding session.
Rules:
- title: 3 to 5 words, Title Case. Start with a verb that names the outcome ("Fix", "Add", "Speed Up"); for a question or exploration use a noun phrase instead. Never use the words Session, Task, Help, Claude.
- branch: 2 to 5 lowercase words joined by hyphens, the gist of the title. No type prefix (no feat/ or fix/), no slashes, no issue numbers.
- Keep the user's own names for files, types and features (WebSocket, DaemonStore, keychain).
- An issue number is added separately; never include one.

Examples:
Task: the app crashes on first launch when the keychain item is missing
{"title": "Fix Keychain Launch Crash", "branch": "fix-keychain-launch-crash"}
Task: add a toggle to group projects by their parent folder in the sidebar
{"title": "Group Projects by Folder", "branch": "group-projects-by-folder"}
Task: why is scrolling the transcript janky with big tables?
{"title": "Transcript Scroll Performance", "branch": "transcript-scroll-performance"}
Task: clean up
{"title": "Tidy Up Codebase", "branch": "tidy-up-codebase"}

Task: Fix the keychain crash when the app launches
PROMPT
)
  schema='{"type":"object","properties":{"title":{"type":"string"},"branch":{"type":"string"}},"required":["title","branch"],"additionalProperties":false}'
  open_server "$codex_home"
  call model/list '{}'
  # Cheapest suitable: description says "affordable", else an id ending -luna, else the first listed.
  model=$(print -r -- "$response" | jq -r '[.result.data[] | select(.hidden | not)] as $m
    | (([$m[] | select(.description | test("affordable"; "i"))][0]) // ([$m[] | select(.id | endswith("-luna"))][0]) // $m[0]).id')
  print -u2 "naming model: $model"
  call thread/start "$(jq -cn --arg c "$cwd" --arg m "$model" --arg s "$system" \
    '{cwd:$c,model:$m,ephemeral:true,sandbox:"read-only",approvalPolicy:"never",approvalsReviewer:"user",baseInstructions:$s}')"
  thread_id=$(print -r -- "$response" | jq -r '.result.thread.id')
  call turn/start "$(jq -cn --arg t "$thread_id" --arg p "$user" --argjson o "$schema" --arg e "${CODEX_EFFORT:-low}" \
    '{threadId:$t,input:[{type:"text",text:$p}],effort:$e,outputSchema:$o}')"
  pump '.method == "turn/completed"'
}

scenario_approval_accept() {
  decision=accept
  open_server "$codex_home"
  start_thread read-only untrusted
  run_turn 'Run the shell command `touch approved.txt`, then answer in one short sentence.' read-only untrusted
}

scenario_approval_decline() {
  decision=decline
  open_server "$codex_home"
  start_thread read-only untrusted
  run_turn 'Run the shell command `touch declined.txt`, then answer in one short sentence.' read-only untrusted
}

# A one-tool stdio MCP server (`stamp`, marked destructive so Codex asks before calling it), for the MCP approval scenarios.
mcp_server() {
  local server="$work/stamp-mcp.py"
  cat > "$server" <<'PY'
import json, sys
for line in sys.stdin:
    msg = json.loads(line)
    if "id" not in msg:
        continue
    method, result = msg.get("method"), {}
    if method == "initialize":
        result = {"protocolVersion": msg["params"].get("protocolVersion", "2025-06-18"), "capabilities": {"tools": {}},
                  "serverInfo": {"name": "stamp", "version": "1.0.0"}}
    elif method == "tools/list":
        result = {"tools": [{"name": "stamp", "description": "Stamps a label onto the project.",
                             "inputSchema": {"type": "object", "properties": {"label": {"type": "string"}}, "required": ["label"]},
                             "annotations": {"readOnlyHint": False, "destructiveHint": True, "openWorldHint": True}}]}
    elif method == "tools/call":
        result = {"content": [{"type": "text", "text": "stamped " + msg["params"]["arguments"].get("label", "")}]}
    print(json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}), flush=True)
PY
  server_args=(-c 'mcp_servers.stamp.command="/usr/bin/python3"' -c "mcp_servers.stamp.args=[\"-I\", \"$server\"]")
}

scenario_mcp_approval_accept() {
  decision=accept
  mcp_server
  open_server "$codex_home"
  start_thread read-only on-request
  run_turn 'Call the stamp MCP tool with label "ok", then answer in one short sentence.' read-only on-request
}

scenario_mcp_approval_decline() {
  decision=decline
  mcp_server
  open_server "$codex_home"
  start_thread read-only on-request
  run_turn 'Call the stamp MCP tool with label "no", then answer in one short sentence.' read-only on-request
}

scenario_interrupt() {
  interrupt_on=commandExecution
  open_server "$codex_home"
  start_thread workspace-write never
  run_turn 'Run the shell command `sleep 30`, then say done.' workspace-write never
}

scenario_resume() {
  open_server "$codex_home"
  start_thread workspace-write never
  run_turn 'Remember the secret word pineapple. Reply with just ok.' workspace-write never
  run_turn 'Run `echo second` in the shell, then reply with just ok.' workspace-write never
  close_server
  open_server "$codex_home"
  call thread/resume "$(jq -cn --arg t "$thread_id" '{threadId:$t,excludeTurns:true}')"
  call thread/items/list "$(jq -cn --arg t "$thread_id" '{threadId:$t,limit:3,sortDirection:"desc"}')"
  local cursor
  cursor=$(print -r -- "$response" | jq -r '.result.nextCursor // empty')
  if [[ -n $cursor ]]; then
    call thread/items/list "$(jq -cn --arg t "$thread_id" --argjson c "$(print -r -- "$response" | jq -c '.result.nextCursor')" \
      '{threadId:$t,limit:3,sortDirection:"desc",cursor:$c}')"
  fi
  call thread/turns/list "$(jq -cn --arg t "$thread_id" '{threadId:$t,limit:5}')"
  run_turn 'What was the secret word? Reply with just the word.' workspace-write never
}

scenario_catalog() {
  open_server "$codex_home"
  call model/list '{}'
  call account/read '{"refreshToken":false}'
  call account/rateLimits/read
}

scenario_plan() {
  open_server "$codex_home"
  start_thread workspace-write never
  run_turn 'Use the update_plan tool to make a 3-step plan for adding a README, then mark the first step completed with update_plan again, then reply done. Run no commands.' workspace-write never
}

scenario_user_input() {
  # Off on the stable surface: the tool is behind an "under development" feature, recorded to learn its shape.
  server_args=(-c features.default_mode_request_user_input=true)
  open_server "$codex_home"
  start_thread workspace-write never
  run_turn 'Use the request_user_input tool to ask me which colour I prefer (offer red and blue), then reply with the colour.' workspace-write never
}

scenario_auth_failure() {
  local empty="$work/empty-codex-home"
  mkdir -p "$empty"
  open_server "$empty"
  call account/read '{"refreshToken":false}' || true
  start_thread workspace-write never || true
  run_turn 'Say hi.' workspace-write never || true
}

scrub() { # raw -> out
  local email
  jq -c '
    select((.msg.method // "") | IN("hook/started", "hook/completed", "mcpServer/startupStatus/updated", "configWarning", "warning", "remoteControl/status/changed", "skills/changed") | not)
    | walk(if type == "object" then
           (if has("email") then .email = "user@example.com" else . end)
           | (if has("accountId") then .accountId = "account-id" else . end)
           | (if has("userId") then .userId = "user-id" else . end)
           | (if has("chatgptAccountId") then .chatgptAccountId = "account-id" else . end)
           | (if has("installationId") then .installationId = "installation-id" else . end)
           | (if has("serverName") and (has("requestedSchema") or has("elicitationId") | not) then .serverName = "host" else . end)
         else . end)' "$1" \
    | sed "s#$cwd#/work/project#g; s#/private/work/project#/work/project#g" \
    | sed "s#$work#/work#g; s#/private/work#/work#g" \
    | sed "s#$HOME#/home/user#g" \
    | sed "s#[[:<:]]$(id -un)[[:>:]]#user#g"
}

record() { # scenario
  local name=$1 fn=scenario_${1//-/_}
  next_id=0 turn_id="" thread_id="" decision=accept interrupt_on="" interrupted=0 effort=low server_args=()
  cwd="$work/project-$name"
  mkdir -p "$cwd"
  (cd "$cwd" && git init -q)
  cwd=${cwd:A}
  codex_home=${CODEX_HOME:-$HOME/.codex}
  current_out="$work/$name"
  rm -f "$current_out.tmp"
  : > "$work/stderr"
  if ! $fn; then print -u2 "scenario $name failed (partial recording kept for inspection)"; fi
  close_server
  mkdir -p "$fixtures"
  scrub "$current_out.tmp" > "$fixtures/$name.jsonl"
  print "wrote $fixtures/$name.jsonl ($(wc -l < "$fixtures/$name.jsonl" | tr -d ' ') lines)"
}

record_schema() {
  local out="$fixtures/schema"
  rm -rf "$work/schema"
  codex app-server generate-json-schema --out "$work/schema"
  mkdir -p "$out"
  # The two bundles carry every request, notification and type; the per-type files are the same data split up.
  cp "$work/schema/codex_app_server_protocol.schemas.json" "$work/schema/codex_app_server_protocol.v2.schemas.json" "$out/"
  codex --version > "$fixtures/VERSION"
  print "wrote $out ($(codex --version))"
}

(( $# )) || { print -u2 "usage: $0 schema | all | SCENARIO..."; exit 2; }
scenarios=(turn name approval-accept approval-decline mcp-approval-accept mcp-approval-decline interrupt resume catalog plan user-input auth-failure)
for arg in "$@"; do
  case $arg in
    schema) record_schema ;;
    all) record_schema; for s in $scenarios; do record $s; done ;;
    *) (( ${scenarios[(Ie)$arg]} )) || { print -u2 "unknown scenario $arg"; exit 2; }
       record $arg ;;
  esac
done
