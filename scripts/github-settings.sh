#!/usr/bin/env bash
# Applies the repository settings decided in #1189 to $GH_REPO (default hsousa/percolator). Idempotent: run it now and
# again right after the repo goes public. On the free plan the `main` ruleset, secret scanning + push protection,
# private vulnerability reporting and the fork-PR approval policy need a public repo: while private they are skipped
# and named. Stops at the first failing call (exit non-zero). Test: scripts/tests/test-github-settings.sh.
# What isn't here: the social preview image (no API; upload resources/brand/Percolator-social.png in Settings > General).
set -euo pipefail

repo=${GH_REPO:-hsousa/percolator}
put() { # put <method> <path>: the JSON body on stdin
  gh api --silent -X "$1" "repos/$repo$2" --input - || { echo "github-settings: $1 $2 failed" >&2; exit 1; }
}

private=$(gh api "repos/$repo" --jq .private) || private=""
if [[ "$private" != true && "$private" != false ]]; then
  echo "github-settings: can't read $repo's visibility (gh auth, repo name?)" >&2
  exit 1
fi

# Metadata, merge methods (squash only: one `type: description (#issue)` commit per PR, the PR's sign-offs kept in its
# body), features off (one inbox: issues, tracked by issue type, Priority field and status; no Projects board).
put PATCH "" << 'EOF'
{
  "description": "A native agentic IDE for macOS and iOS: coding agents side by side in git worktrees, with terminals, a browser and an iOS simulator they can drive, and your Macs on your iPhone.",
  "homepage": "https://butitworks.com/percolator/",
  "has_discussions": false,
  "has_projects": false,
  "has_wiki": false,
  "allow_squash_merge": true,
  "allow_merge_commit": false,
  "allow_rebase_merge": false,
  "squash_merge_commit_title": "PR_TITLE",
  "squash_merge_commit_message": "COMMIT_MESSAGES",
  "delete_branch_on_merge": true,
  "web_commit_signoff_required": true
}
EOF
put PUT /topics << 'EOF'
{"names": ["macos", "ios", "swift", "swiftui", "ide", "ai-agents", "coding-agents", "terminal", "mcp", "git-worktree"]}
EOF
gh label create agent --description "Opened by an AI agent" --color 5319E7 --force -R "$repo" > /dev/null

# Actions: GitHub-owned + verified creators only, pinned by SHA; read-only token that can't approve PRs.
put PUT /actions/permissions << 'EOF'
{"enabled": true, "allowed_actions": "selected", "sha_pinning_required": true}
EOF
put PUT /actions/permissions/selected-actions << 'EOF'
{"github_owned_allowed": true, "verified_allowed": true, "patterns_allowed": []}
EOF
put PUT /actions/permissions/workflow << 'EOF'
{"default_workflow_permissions": "read", "can_approve_pull_request_reviews": false}
EOF

# Dependabot: alerts and security-fix PRs (version updates: .github/dependabot.yml, #715).
put PUT /vulnerability-alerts < /dev/null
put PUT /automated-security-fixes < /dev/null

if [[ "$private" == true ]]; then
  echo "github-settings: applied; skipped while private (run again after the flip): fork-PR approval, secret scanning" \
    "+ push protection, private vulnerability reporting, the main ruleset"
  exit 0
fi

# Every fork PR's workflow run waits for approval (the 90-minute macOS CI job is free once public: an abuse target).
put PUT /actions/permissions/fork-pr-contributor-approval << 'EOF'
{"approval_policy": "all_external_contributors"}
EOF
put PATCH "" << 'EOF'
{"security_and_analysis": {"secret_scanning": {"status": "enabled"}, "secret_scanning_push_protection": {"status": "enabled"}}}
EOF
put PUT /private-vulnerability-reporting < /dev/null

# `main`: no deletion or force-push; others land through a PR, squash only, CI `test` (ci.yml), `dco` (dco.yml) and `release-note` (release-note.yml)
# green. Admins (the maintainer) bypass: /ptr:done fast-forwards main directly. 15368 = the GitHub Actions app.
ruleset=$(cat << 'EOF'
{
  "name": "main",
  "target": "branch",
  "enforcement": "active",
  "conditions": {"ref_name": {"include": ["~DEFAULT_BRANCH"], "exclude": []}},
  "bypass_actors": [{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}],
  "rules": [
    {"type": "deletion"},
    {"type": "non_fast_forward"},
    {"type": "pull_request", "parameters": {
      "required_approving_review_count": 0, "dismiss_stale_reviews_on_push": false,
      "require_code_owner_review": false, "require_last_push_approval": false,
      "required_review_thread_resolution": false, "allowed_merge_methods": ["squash"]}},
    {"type": "required_status_checks", "parameters": {
      "strict_required_status_checks_policy": false,
      "required_status_checks": [{"context": "test", "integration_id": 15368}, {"context": "dco", "integration_id": 15368}, {"context": "release-note", "integration_id": 15368}]}}
  ]
}
EOF
)
id=$(gh api "repos/$repo/rulesets" --jq '.[] | select(.name == "main") | .id')
if [[ -n "$id" ]]; then
  put PUT "/rulesets/$id" <<< "$ruleset"
else
  put POST /rulesets <<< "$ruleset"
fi
echo "github-settings: applied (public)"
