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
#   --then PROMPT        after the first result, send PROMPT as a second turn
#   --model MODEL        default: haiku
#
# AskUserQuestion requests are answered with each question's first option.
# Output: packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/NAME.jsonl, scrubbed of
# hook output, plugin/skill/MCP inventories, thinking signatures and the recording directory.
set -euo pipefail
root=${0:A:h:h}
name=$1 prompt=$2
shift 2
mode="" deny=0 interrupt=0 followup="" model=haiku extra=()
while (( $# )); do
  case $1 in
    --mode) mode=$2; shift 2 ;;
    --deny) deny=1; shift ;;
    --interrupt) interrupt=1; shift ;;
    --then) followup=$2; shift 2 ;;
    --model) model=$2; shift 2 ;;
    --) shift; extra=("$@"); break ;;
    *) print -u2 "unknown option $1"; exit 2 ;;
  esac
done

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/project"
cd "$work/project"
git init -q
cwd=${PWD:A}
raw="$work/raw.jsonl"
: > "$raw"

args=(-p --input-format stream-json --output-format stream-json --verbose --include-partial-messages
      --permission-prompt-tool stdio --model "$model")
[[ -n $mode ]] && args+=(--permission-mode "$mode")
args+=("${extra[@]}")

coproc command claude "${args[@]}" 2>"$work/stderr"
jq -cn --arg p "$prompt" '{type:"user",message:{role:"user",content:$p}}' >&p
interrupted=0 results=0
while IFS= read -r line <&p; do
  print -r -- "$line" >> "$raw"
  kind=$(print -r -- "$line" | jq -r '.type + "/" + (.request.subtype // .subtype // .event.type // "")')
  case $kind in
    stream_event/content_block_delta)
      if (( interrupt && !interrupted )); then
        interrupted=1
        jq -cn '{type:"control_request",request_id:"recorder-interrupt",request:{subtype:"interrupt"}}' >&p
      fi ;;
    control_request/can_use_tool)
      print -r -- "$line" | jq -c --argjson deny $deny '
        .request as $r
        | {type:"control_response",response:{subtype:"success",request_id:.request_id,response:(
            if $r.tool_name == "AskUserQuestion" then
              {behavior:"allow",updatedInput:($r.input + {answers:($r.input.questions | map({key:.question,value:.options[0].label}) | from_entries)})}
            elif $deny == 1 then {behavior:"deny",message:"User denied"}
            else {behavior:"allow",updatedInput:$r.input} end)}}' >&p ;;
    result/*)
      results=$((results + 1))
      if (( results == 1 )) && [[ -n $followup ]]; then
        jq -cn --arg p "$followup" '{type:"user",message:{role:"user",content:$p}}' >&p
      else
        break
      fi ;;
  esac
done

out="$root/packages/PercolatorCore/Tests/PercolatorCoreTests/Fixtures/claude/$name.jsonl"
mkdir -p "${out:h}"
jq -c '
  select(.type != "system" or ((.subtype // "") | IN("hook_started", "hook_response", "commands_changed") | not))
  | if .type == "system" and .subtype == "init" then
      .slash_commands = ["compact", "context", "review"]
      | .tools = ["AskUserQuestion", "Bash", "Edit", "Read", "TodoWrite"]
      | .mcp_servers = [] | .plugins = [] | .skills = [] | .agents = [] | .plugin_errors = []
      | .output_style = "default"
      | del(.memory_paths, .messaging_socket_path)
    else . end
  | walk(if type == "object" and has("signature") then .signature = "sig" else . end)
' "$raw" | sed "s#$cwd#/work/project#g; s#/private/work/project#/work/project#g" > "$out"
print "wrote $out ($(wc -l < "$out" | tr -d ' ') lines)"
