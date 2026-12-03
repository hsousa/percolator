# GitHub issues, board and repo settings

Read before creating, moving or cancelling an issue by hand (the `/ptr:*` commands already do the routine moves), or changing a repository setting.

- Repo `hsousa/percolator`. Labels: type (`feature`, `bug`, `scaffolding`, `design`), priority (`P1-high`, `P2-medium`, `P3-low`), `area:*`; `epic` holds sub-issues; `agent` = opened by an AI agent (every `/ptr:create-issue` issue, the maintainer's included); milestone `v1`. Create with `/ptr:create-issue`.
- Board "Percolator": https://github.com/users/hsousa/projects/3, project id `PVT_kwHOAB-B8s4BnzZj`; `gh` needs the `project` scope. A private user project; the repo's own Projects tab is off (`has_projects: false`), which doesn't affect the board.
- Status field `PVTSSF_lAHOAB-B8s4BnzZjzhmWVLU`. New issues -> Todo (board workflow); `/ptr:issue` -> In Progress (`47fc9ee4`); `/ptr:done` -> Done; Cancelled by hand: `gh project item-edit` with option `29603e5f`.
- Priority/Type board fields unused (labels carry them).

## Repo settings (#1189)

- `scripts/github-settings.sh` is the source of truth: change a setting there and rerun it (idempotent), never only in the web UI. Free plan: the `main` ruleset, secret scanning + push protection, private vulnerability reporting and the fork-PR approval policy need a public repo; while private the script skips and names them. Rerun it right after the visibility flip (#1191).
- `main` ruleset: no deletion or force-push; non-admins need a PR, squash only, required checks `test` (ci.yml), `dco` (dco.yml) and `release-note` (release-note.yml, #1237), no approval count. Repository admins bypass always: `/ptr:done` fast-forwards `main` directly. A history rewrite (#1187) happens before the ruleset exists.
- Merge: squash only, PR title + commit messages (contributors' `Signed-off-by` lines land in the squash body); head branches deleted. Web commits are signed off.
- Actions: GitHub-owned + verified actions only, SHA pins required (an unpinned or third-party `uses:` fails the run); token read-only, can't approve PRs; every outside contributor's run waits for approval.
- Dependabot: alerts + security-fix PRs only, no version updates (no `dependabot.yml`). Bot commits are exempt from the DCO check.
- Discussions, wiki off; issue forms in `.github/ISSUE_TEMPLATE` (blank issues off; vulnerabilities link to private reporting).
- Social preview image: no API. Upload `resources/brand/Percolator-social.png` (from `resources/brand/render-social.sh`) in Settings > General.
