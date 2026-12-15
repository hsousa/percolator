# GitHub issues and repo settings

Read before creating, moving or cancelling an issue by hand (the `/ptr:*` commands already do the routine moves), or changing a repository setting.

- Repo `hsousa/percolator`. Create with `/ptr:create-issue`. Types, issue fields and statuses are account-level (Settings > Planning), shared with every `hsousa` repo; read ids with GraphQL `repository { issueTypes issueFields planningStatuses }` (`user.issueTypes` is FORBIDDEN to the CLI token) (#1285).
- **Type** (`gh issue create/edit --type`): `Feature` (new behaviour; a parent broken into sub-issues), `Bug`, `Task` (infra, tooling, cleanup). Ids: Task `IT_kwDOAB-B8s4CfHVu`, Bug `IT_kwDOAB-B8s4CfHVv`, Feature `IT_kwDOAB-B8s4CfHVw`. No type or priority labels; no epic label or type: a parent is a Feature with sub-issues (search ignores `has:sub-issues`; find parents via GraphQL `subIssues`).
- **Priority** issue field `IFSS_kgDOAwiokA` (GraphQL `setIssueFieldValue`, no gh flag): Urgent `IFSSO_kgDOBVAF5A`, High `IFSSO_kgDOBVAF5Q`, Medium `IFSSO_kgDOBVAF5g`, Low `IFSSO_kgDOBVAF5w`. Effort, Start/Target date fields unused.
- **Status** (GraphQL `setIssueStatus`, no gh flag; public preview): Backlog `IS_kgAC` (not ready: needs scoping, design or breakdown), Todo `IS_kgAD` (ready), In progress `IS_kgAE` (`/ptr:issue`), In review `IS_kgAI`, Done `IS_kgAF`, Not planned `IS_kgAG`, Duplicate `IS_kgAH`. New issues default to Backlog (`/ptr:create-issue` sets Todo when scoped). Closing sets Done (`/ptr:done`); cancel with `gh issue close --reason "not planned"`, duplicates with `--duplicate-of <n>`.
- **Labels**: `area:*`; `agent` = opened by an AI agent (every `/ptr:create-issue` issue, the maintainer's included).
- No Projects board: issue statuses replaced the private board "Percolator" (user project 3, closed), which GitHub doesn't sync with issue status. Board view: a repository saved view in board layout grouped by status.

## Repo settings (#1189)

- `scripts/github-settings.sh` is the source of truth: change a setting there and rerun it (idempotent), never only in the web UI. Free plan: the `main` ruleset, secret scanning + push protection, private vulnerability reporting and the fork-PR approval policy need a public repo; while private the script skips and names them. Rerun it right after the visibility flip (#1191).
- `main` ruleset: no deletion or force-push; non-admins need a PR, squash only, required checks `test` (ci.yml), `dco` (dco.yml) and `release-note` (release-note.yml, #1237), no approval count. Repository admins bypass always: `/ptr:done` fast-forwards `main` directly. A history rewrite (#1187) happens before the ruleset exists.
- Merge: squash only, PR title + commit messages (contributors' `Signed-off-by` lines land in the squash body); head branches deleted. Web commits are signed off.
- Actions: GitHub-owned + verified actions only, SHA pins required (an unpinned or third-party `uses:` fails the run); token read-only, can't approve PRs; every outside contributor's run waits for approval.
- Dependabot: alerts + security-fix PRs (settings here; an alert with no PR gets an issue from `deps-check.yml`, #1406); version updates only for `website` npm + Actions (`.github/dependabot.yml`, #715; SwiftPM never: `ci.md` Dependencies). Bot commits are exempt from the DCO check.
- Discussions, wiki off; issue forms in `.github/ISSUE_TEMPLATE` (blank issues off; vulnerabilities link to private reporting).
- Social preview image: no API. Upload `resources/brand/Percolator-social.png` (from `resources/brand/render-social.sh`) in Settings > General.
