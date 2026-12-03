#!/usr/bin/env bash
# Tests scripts/github-settings.sh (#1189) against a stub gh. Run: scripts/tests/test-github-settings.sh
set -uo pipefail

here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" &> /dev/null && pwd)
settings="$here/../github-settings.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0
check() {
  if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failures=$((failures + 1)); fi
}

# Stub gh: logs each call as one line in calls, and the JSON body of `--input -` as body-<n>; answers the visibility
# and ruleset lookups; GH_STUB_FAIL=<substring> fails the first call containing it.
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'EOF'
#!/usr/bin/env bash
n=$(($(wc -l < "$GH_STUB/calls" 2> /dev/null || echo 0) + 1))
echo "$*" >> "$GH_STUB/calls"
for arg in "$@"; do [[ "$arg" == "--input" ]] && cat > "$GH_STUB/body-$n"; done
[[ -n "${GH_STUB_FAIL:-}" && "$*" == *"$GH_STUB_FAIL"* ]] && { echo "HTTP 422" >&2; exit 1; }
case "$*" in
  *"--jq .private"*) echo "$GH_STUB_PRIVATE" ;;
  *"/rulesets --jq"*) [[ -n "${GH_STUB_RULESET:-}" ]] && echo "$GH_STUB_RULESET" ;;
esac
exit 0
EOF
chmod +x "$work/bin/gh"
export GH_STUB="$work" PATH="$work/bin:$PATH" GH_REPO=o/r
reset() { rm -f "$work/calls" "$work"/body-*; }
calls() { cat "$work/calls" 2> /dev/null; }
# body <call substring>: the JSON sent by the first call containing it.
body() {
  local n
  n=$(calls | grep -nF -- "$1" | head -n 1 | cut -d: -f1)
  [[ -n "$n" ]] && cat "$work/body-$n" 2> /dev/null
}
jqb() { body "$1" | jq -e "$2" > /dev/null 2>&1; }
bodies() { cat "$work"/body-* 2> /dev/null; }
# anyjq <filter>: some body sent satisfies it.
anyjq() { local f; for f in "$work"/body-*; do [[ -s "$f" ]] && jq -e "$1" "$f" > /dev/null 2>&1 && return 0; done; return 1; }

# Private: what works now is applied, the public-only steps are skipped and named.
reset
out=$(GH_STUB_PRIVATE=true "$settings" 2>&1)
check "private: exit 0" '[[ $? -eq 0 ]]'
check "private: repo patched" 'calls | grep -q -- "-X PATCH repos/o/r --input -"'
check "private: squash only" 'jqb "PATCH repos/o/r --input" ".allow_squash_merge == true and .allow_merge_commit == false and .allow_rebase_merge == false"'
check "private: squash message = PR title + commit messages" 'jqb "PATCH repos/o/r --input" ".squash_merge_commit_title == \"PR_TITLE\" and .squash_merge_commit_message == \"COMMIT_MESSAGES\""'
check "private: branch delete, web sign-off" 'jqb "PATCH repos/o/r --input" ".delete_branch_on_merge == true and .web_commit_signoff_required == true"'
check "private: discussions, projects, wiki off" 'jqb "PATCH repos/o/r --input" ".has_discussions == false and .has_projects == false and .has_wiki == false"'
check "private: homepage" 'jqb "PATCH repos/o/r --input" ".homepage == \"https://butitworks.com/percolator/\""'
check "private: description" 'jqb "PATCH repos/o/r --input" ".description | length > 20"'
check "private: topics" 'jqb "repos/o/r/topics" ".names | index(\"macos\") and index(\"ai-agents\")"'
check "private: agent label" 'calls | grep -q "label create agent .*--force"'
check "private: actions limited to GitHub-owned + verified, SHA pins" 'jqb "-X PUT repos/o/r/actions/permissions --input" ".allowed_actions == \"selected\" and .sha_pinning_required == true"'
check "private: selected actions" 'jqb "actions/permissions/selected-actions" ".github_owned_allowed == true and .verified_allowed == true and .patterns_allowed == []"'
check "private: read-only token, no PR approvals" 'jqb "actions/permissions/workflow" ".default_workflow_permissions == \"read\" and .can_approve_pull_request_reviews == false"'
check "private: Dependabot alerts" 'calls | grep -q -- "-X PUT repos/o/r/vulnerability-alerts"'
check "private: Dependabot security updates" 'calls | grep -q -- "-X PUT repos/o/r/automated-security-fixes"'
check "private: no ruleset call" '! calls | grep -q rulesets'
check "private: no secret scanning call" '! bodies | grep -q secret_scanning'
check "private: no vulnerability reporting call" '! calls | grep -q private-vulnerability-reporting'
check "private: no fork approval call" '! calls | grep -q fork-pr-contributor-approval'
check "private: names what it skipped" '[[ "$out" == *"skipped while private"*ruleset* ]]'

# Public, no ruleset yet: everything, the ruleset created.
reset
out=$(GH_STUB_PRIVATE=false "$settings" 2>&1)
check "public: exit 0" '[[ $? -eq 0 ]]'
check "public: still the private-time steps" 'calls | grep -q -- "-X PATCH repos/o/r --input -"'
check "public: fork runs need approval" 'jqb "fork-pr-contributor-approval" ".approval_policy == \"all_external_contributors\""'
check "public: secret scanning + push protection" 'anyjq ".security_and_analysis.secret_scanning.status == \"enabled\" and .security_and_analysis.secret_scanning_push_protection.status == \"enabled\""'
check "public: private vulnerability reporting" 'calls | grep -q -- "-X PUT repos/o/r/private-vulnerability-reporting"'
check "public: ruleset created" 'calls | grep -q -- "-X POST repos/o/r/rulesets --input -"'
rs='-X POST repos/o/r/rulesets'
check "ruleset: active on the default branch" 'jqb "$rs" ".name == \"main\" and .target == \"branch\" and .enforcement == \"active\" and .conditions.ref_name.include == [\"~DEFAULT_BRANCH\"]"'
check "ruleset: admin always bypasses" 'jqb "$rs" ".bypass_actors == [{\"actor_id\": 5, \"actor_type\": \"RepositoryRole\", \"bypass_mode\": \"always\"}]"'
check "ruleset: no deletion, no force-push" 'jqb "$rs" "[.rules[].type] | index(\"deletion\") and index(\"non_fast_forward\")"'
check "ruleset: PR, squash only, no approval count" 'jqb "$rs" ".rules[] | select(.type == \"pull_request\") | .parameters.allowed_merge_methods == [\"squash\"] and .parameters.required_approving_review_count == 0"'
check "ruleset: CI test, DCO, release note required, from Actions" 'jqb "$rs" "[.rules[] | select(.type == \"required_status_checks\") | .parameters.required_status_checks[] | select(.integration_id == 15368) | .context] | sort == [\"dco\", \"release-note\", \"test\"]"'
check "public: nothing skipped" '[[ "$out" != *"skipped while private"* ]]'

# Rerun with the ruleset present: updated in place, never a duplicate.
reset
GH_STUB_PRIVATE=false GH_STUB_RULESET=42 "$settings" > /dev/null 2>&1
check "rerun: exit 0" '[[ $? -eq 0 ]]'
check "rerun: ruleset updated" 'calls | grep -q -- "-X PUT repos/o/r/rulesets/42 --input -"'
check "rerun: no second ruleset" '! calls | grep -q -- "-X POST repos/o/r/rulesets"'

# A failing call: non-zero, names it, nothing after it.
reset
out=$(GH_STUB_PRIVATE=false GH_STUB_FAIL=selected-actions "$settings" 2>&1)
check "failure: non-zero" '[[ $? -ne 0 ]]'
check "failure: stops there" '! calls | grep -q rulesets'

# Unknown visibility (gh can't read the repo): non-zero, nothing written.
reset
GH_STUB_PRIVATE="" "$settings" > /dev/null 2>&1
check "unknown visibility: non-zero" '[[ $? -ne 0 ]]'
check "unknown visibility: nothing written" '! calls | grep -q -- " -X "'

((failures == 0)) && echo "all passed" || { echo "$failures failed"; exit 1; }
