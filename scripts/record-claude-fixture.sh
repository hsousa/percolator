#!/bin/zsh
# Record a real Claude Code stream-json run as a test fixture (spends a few cents of tokens).
#
# Usage:
#   scripts/record-claude-fixture.sh NAME PROMPT [options] [-- extra claude args]
#
# Options:
#   --mode MODE          --permission-mode passed to claude (e.g. manual to force permission prompts)
#   --deny               answer every tool permission request with deny (default: allow)
#   --interrupt          send an interrupt at the first streamed delta
#   --stop-task          after the first background command starts (system/task_started, local_bash), send a stop_task control request for it
#   --then PROMPT        after the first result, send PROMPT as a second turn
#   --idle SECS          after the last result, keep recording for SECS seconds (turns a background task wakes the idle
#                        agent for, each a `result` with `origin.kind` "task-notification")
#   --mid-turn PROMPT    send PROMPT at the first tool call of a turn after the first result (use with --idle and a PROMPT
#                        whose background task wakes the agent into a turn with a tool call): Claude folds it into that turn
#   --model MODEL        default: haiku
#   --notes TEXT         AskUserQuestion answers also carry `annotations`: TEXT as each question's notes, plus the first
#                        option's preview when it has one
#   --transcript         also write Claude's own session transcript (scrubbed the same way) as transcript-NAME.jsonl
#   --relaunch PROMPT    after the first result, SIGTERM claude (as an idle retirement does, so a background command still
#                        running is orphaned), resume the conversation in a new process and send PROMPT; the fixture is
#                        only the new process's output (its startup notification turn for the orphan, then PROMPT's)
#   --skill NAME         give the recording project a skill NAME (`.claude/skills/NAME/SKILL.md`, answer "Skill loaded." and
#                        stop), so a Skill call or `/NAME` loads a known skill, never one of the user's own
#
# AskUserQuestion requests are answered with each question's first option.
# Output: packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/NAME.jsonl, scrubbed of
# hook output, plugin/skill/MCP inventories, thinking signatures, the recording directory, Claude's per-user temp roots
# (/private/tmp/claude-<uid>/<slug>/ becomes /tmp/claude/work-project/, so /tasks/<id>.output keeps its shape) and the
# user's home directory and login name.
set -euo pipefail
root=${0:A:h:h}
name=$1 prompt=$2
shift 2
mode="" deny=0 interrupt=0 stoptask=0 stopped=0 followup="" model=haiku notes="" transcript=0 idle=0 relaunch="" skill="" midturn="" midsent=0 extra=()
while (( $# )); do
  case $1 in
    --mode) mode=$2; shift 2 ;;
    --deny) deny=1; shift ;;
    --interrupt) interrupt=1; shift ;;
    --stop-task) stoptask=1; shift ;;
    --then) followup=$2; shift 2 ;;
    --idle) idle=$2; shift 2 ;;
    --model) model=$2; shift 2 ;;
    --notes) notes=$2; shift 2 ;;
    --transcript) transcript=1; shift ;;
    --relaunch) relaunch=$2; shift 2 ;;
    --skill) skill=$2; shift 2 ;;
    --mid-turn) midturn=$2; shift 2 ;;
    --) shift; extra=("$@"); break ;;
    *) print -u2 "unknown option $1"; exit 2 ;;
  esac
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/project"
cd "$work/project"
git init -q
if [[ -n $skill ]]; then
  mkdir -p ".claude/skills/$skill"
  print -r -- "---
name: $skill
description: Fixture skill. Use only when asked to run $skill.
---

# Fixture skill

Answer with exactly \"Skill loaded.\" and nothing else. Use no tools." > ".claude/skills/$skill/SKILL.md"
fi
cwd=${PWD:A}
raw="$work/raw.jsonl"
: > "$raw"

args=(-p --input-format stream-json --output-format stream-json --verbose --include-partial-messages
      --permission-prompt-tool stdio --model "$model")
[[ -n $mode ]] && args+=(--permission-mode "$mode")
args+=("${extra[@]}")

# As the daemon launches it (`ClaudeLaunch.strippedVariables`): a recording made from inside a Claude session isn't a nested one.
unset CLAUDECODE CLAUDE_CODE_ENTRYPOINT
# A prompt as the daemon sends it: with a `uuid`, which the answering result names (`user_message_uuids`).
user_line() {
  jq -cn --arg p "$1" --arg id "$(uuidgen | tr '[:upper:]' '[:lower:]')" '{type:"user",uuid:$id,message:{role:"user",content:$p}}'
}
record() {
  coproc command claude "${args[@]}" "${@:2}" 2>"$work/stderr"
  claude_pid=$!
  user_line "$1" >&p
  interrupted=0 results=0 deadline=0
  while true; do
    if (( deadline )); then
      (( SECONDS < deadline )) || break
      # A failed read under `set -e` must not end the script. zsh's `read -t` fails the same way on a timeout and at the end
      # of output: a timeout while claude lives keeps waiting, claude gone stops.
      if IFS= read -r -t 2 line <&p; then :
      elif kill -0 $claude_pid 2>/dev/null; then continue
      else break
      fi
    else
      IFS= read -r line <&p || break
    fi
    print -r -- "$line" >> "$raw"
    kind=$(print -r -- "$line" | jq -r '.type + "/" + (.request.subtype // .subtype // .event.type // "")')
    case $kind in
      stream_event/content_block_delta)
        if (( interrupt && !interrupted )); then
          interrupted=1
          jq -cn '{type:"control_request",request_id:"recorder-interrupt",request:{subtype:"interrupt"}}' >&p
        fi ;;
      control_request/can_use_tool)
        print -r -- "$line" | jq -c --argjson deny $deny --arg notes "$notes" '
          .request as $r
          | {type:"control_response",response:{subtype:"success",request_id:.request_id,response:(
              if $r.tool_name == "AskUserQuestion" then
                {behavior:"allow",updatedInput:($r.input + {answers:($r.input.questions | map({key:.question,value:.options[0].label}) | from_entries)}
                  + (if $notes == "" then {} else {annotations:($r.input.questions | map({key:.question,value:(
                      {notes:$notes} + (if .options[0].preview then {preview:.options[0].preview} else {} end))}) | from_entries)} end))}
              elif $deny == 1 then {behavior:"deny",message:"User denied"}
              else {behavior:"allow",updatedInput:$r.input} end)}}' >&p ;;
      system/task_started)
        if (( stoptask && !stopped )) && [[ $(print -r -- "$line" | jq -r '.task_type') == local_bash ]]; then
          stopped=1
          jq -cn --arg id "$(print -r -- "$line" | jq -r '.task_id')" \
            '{type:"control_request",request_id:"recorder-stop-task",request:{subtype:"stop_task",task_id:$id}}' >&p
        fi ;;
      assistant/)
        if [[ -n $midturn ]] && (( results && !midsent )) && print -r -- "$line" | jq -e 'any(.message.content[]; .type == "tool_use")' >/dev/null; then
          midsent=1
          user_line "$midturn" >&p
        fi ;;
      result/*)
        results=$((results + 1))
        if (( results == 1 )) && [[ -n $followup ]]; then
          user_line "$followup" >&p
        elif (( results < ${results_wanted:-1} )); then
          # A result that may be the last one (`--relaunch`): wait for the next a while, not forever.
          (( deadline )) || deadline=$((SECONDS + 120))
        elif (( idle && !deadline )); then
          deadline=$((SECONDS + idle))
        elif (( !deadline || ${results_wanted:-1} > 1 )); then
          break
        fi ;;
    esac
  done
}

if [[ -n $relaunch ]]; then
  # The first process is only the setup: the fixture is what the resumed one prints.
  record "$prompt"
  session=$(jq -r 'select(.type == "system" and .subtype == "init") | .session_id' "$raw" | head -1)
  kill -TERM $claude_pid 2>/dev/null || true
  wait $claude_pid 2>/dev/null || true
  : > "$raw"
  # Two results: the orphan's notification turn Claude runs first, then PROMPT's.
  results_wanted=2 record "$relaunch" --resume "$session"
else
  record "$prompt"
fi

out="$root/packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/$name.jsonl"
mkdir -p "${out:h}"
# The recording directory, Claude's per-user temp roots, the home directory and the login name, out of stdin.
scrub() {
  sed "s#$cwd#/work/project#g; s#/private/work/project#/work/project#g" \
    | sed -E 's#/(private/)?tmp/claude-[0-9]+/[^/" \]+/#/tmp/claude/work-project/#g' \
    | sed "s#$HOME#/home/user#g" \
    | sed "s#[[:<:]]$(id -un)[[:>:]]#user#g"
}
# Streamed tool input arrives in fragments that split paths mid-word ("mp/claude-5", "01/"): consecutive input_json_delta
# events of one block are merged first, so the path scrub below sees whole paths.
jq -cs '
  reduce .[] as $e ([];
    if length > 0 and $e.type == "stream_event" and $e.event.delta.type? == "input_json_delta"
       and .[-1].type == "stream_event" and .[-1].event.delta.type? == "input_json_delta" and .[-1].event.index == $e.event.index
    then .[-1].event.delta.partial_json += $e.event.delta.partial_json
    else . + [$e] end) | .[]
' "$raw" | jq -c '
  select(.type != "system" or ((.subtype // "") | IN("hook_started", "hook_response", "commands_changed") | not))
  | if .type == "system" and .subtype == "init" then
      .slash_commands = ["compact", "context", "review"]
      | .tools = ["AskUserQuestion", "Bash", "Edit", "Read", "TodoWrite"]
      | .mcp_servers = [] | .plugins = [] | .skills = [] | .agents = [] | .plugin_errors = []
      | .output_style = "default"
      | del(.memory_paths, .messaging_socket_path)
    else . end
  | walk(if type == "object" and has("signature") then .signature = "sig" else . end)
' | scrub > "$out"
print "wrote $out ($(wc -l < "$out" | tr -d ' ') lines)"

if (( transcript )); then
  # Claude keeps a session's transcript in a folder named after its working directory, every non-alphanumeric as "-".
  session=$(jq -r 'select(.type == "system" and .subtype == "init") | .session_id' "$raw" | head -1)
  src="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/projects/${cwd//[^A-Za-z0-9]/-}/$session.jsonl"
  [[ -f $src ]] || { print -u2 "no transcript at $src"; exit 1 }
  copy="${out:h}/transcript-$name.jsonl"
  # Only the conversation: attachments and api-request lines carry the system prompt, instructions and account details.
  jq -c 'select(.type | IN("user", "assistant", "system", "queue-operation", "last-prompt"))
    | walk(if type == "object" and has("signature") then .signature = "sig" else . end)' "$src" | scrub > "$copy"
  print "wrote $copy ($(wc -l < "$copy" | tr -d ' ') lines)"
fi
