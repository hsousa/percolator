# GitHub issues and board

Read before creating, moving or cancelling an issue by hand (the `/ptr:*` commands already do the routine moves).

- Repo `hsousa/percolator`. Labels: type (`feature`, `bug`, `scaffolding`, `design`), priority (`P1-high`, `P2-medium`, `P3-low`), `area:*`; `epic` holds sub-issues; milestone `v1`. Create with `/ptr:create-issue`.
- Board "Percolator": https://github.com/users/hsousa/projects/3, project id `PVT_kwHOAB-B8s4BnzZj`; `gh` needs the `project` scope.
- Status field `PVTSSF_lAHOAB-B8s4BnzZjzhmWVLU`. New issues -> Todo (board workflow); `/ptr:issue` -> In Progress (`47fc9ee4`); `/ptr:done` -> Done; Cancelled by hand: `gh project item-edit` with option `29603e5f`.
- Priority/Type board fields unused (labels carry them).
