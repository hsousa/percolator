// My issues: GitHub issues assigned to you, created by you or mentioning you across GitHub, the session's own
// repository's, or those a saved GitHub Project view shows, read with the gh command. Rows open the issue, start a session on it or show the one it has, ask the session's agent about it
// or insert a reference; selecting a row loads the issue's body.
//
// Runs on Percolator's script runner (`percolator-panels`): `render(input)` gets the panel's stdin and returns the view
// tree. Customize copies this folder; edit it freely.
"use strict";

const LIMIT = 100; // issues per run (gh's --limit)
const PROJECT_PAGES = 3; // of 100 items, GitHub's largest page
const MAX_BADGES = 6;
const MAX_BODY = 20000; // characters of an issue's body shown
const MAX_MESSAGE = 300; // characters of a gh error shown
const MAX_CACHED_DETAILS = 50;
const DETAIL_BUDGET = 256 * 1024; // bytes of cached details one tree carries beyond the selected row's
const TREE_BUDGET = 900 * 1024; // bytes of a project's rows and cached details: Percolator refuses a tree over 1 MiB
const MAX_CACHED_LISTS = 8;
const LIST_FRESH_MS = 5 * 60 * 1000; // a toolbar change reuses a list this young instead of fetching again
const DETAILS_FILE = "details.json";
const LISTS_FILE = "lists.json";
const LAST_FILE = "last-list"; // the list the last run showed, so a filter-only change is known
const INSTALL_URL = "https://cli.github.com/";
const DEFAULT_PROMPT = "Work on {repo}#{n}: {title}\n{url}";
const DEFAULT_ASK_PROMPT = "Look at GitHub issue {repo}#{n} ({title}): {url}";
const VIEW_FIELDS = "assignees,author,body,createdAt,labels,milestone,number,state,title,updatedAt,url";
const SEARCH_FIELDS = "author,commentsCount,createdAt,labels,number,repository,state,title,updatedAt,url";
const LIST_FIELDS = "author,createdAt,labels,number,state,title,updatedAt,url";
const HOST = "github.com";
const PROJECT_PERMISSION = "gh auth refresh -s read:project";

const SCOPES = [
  { value: "assigned", title: "Assigned", flag: "--assignee", empty: "No {state}issues are assigned to you." },
  { value: "created", title: "Created", flag: "--author", empty: "You have no {state}issues." },
  { value: "mentioned", title: "Mentioned", flag: "--mentions", empty: "No {state}issues mention you." },
  { value: "repo", title: "This Repo", flag: "--assignee", empty: "This repository has no {state}issues." },
  { value: "project", title: "Project", empty: "This view shows no issues." },
];
const STATES = [
  { value: "open", title: "Open" },
  { value: "closed", title: "Closed" },
  { value: "all", title: "All" },
];
// Newest or highest first, sorted here over the fetched list (never gh's --sort), so changing it fetches nothing.
// `gh issue list` has no comment count short of every comment's body: "This Repo" has no Comments sort.
const SORTS = [
  { value: "updated", title: "Updated", key: (i) => i.updatedAt || "" },
  { value: "created", title: "Created", key: (i) => i.createdAt || "" },
  { value: "number", title: "Number", key: (i) => i.number },
  { value: "comments", title: "Comments", key: (i) => i.comments, searchOnly: true },
];

function render(input) {
  const query = readQuery(input);
  const event = object(input.event);
  const asked = event.kind === "detail" ? issueRef(event.row) : null;

  // Selecting a row or changing the toolbar prints the whole tree again: reuse the list it came from (GitHub's search
  // allows about 30 a minute), so selecting asks gh only for the issue and filtering asks gh nothing. A refresh, a
  // reload or opening the tab fetches again.
  const lists = loadCache(LISTS_FILE, "lists");
  const key = listKey(query);
  const cached = lists.entries[key];
  const fresh = cached && typeof cached.at === "number" && Date.now() - cached.at < LIST_FRESH_MS;
  // Only the filter text changed (the last run asked for the same list): it is filtered here, never fetched, however old.
  const sameList = percolator.cache.read(LAST_FILE) === key;
  // Only which issues have a session changed: the list is drawn again, however old.
  const onlySessions = event.kind === "refresh" && Array.isArray(event.on) && event.on.length === 1 && event.on[0] === "workItems";
  const listed = asked || onlySessions || (event.kind === "state" && (fresh || sameList)) ? cached : undefined;
  percolator.cache.write(LAST_FILE, key);
  const loaded = query.scope === "project" ? loadProject(query, asked, listed) : loadIssues(query, asked, listed);
  if (loaded.tree) {
    // A list that couldn't be fetched again is never reused by a later selection.
    if (!listed && lists.entries[key]) {
      delete lists.entries[key];
      saveCache(LISTS_FILE, "lists", lists, MAX_CACHED_LISTS);
    }
    return loaded.tree;
  }
  if (loaded.entry) {
    store(lists, key, { ...loaded.entry, at: Date.now() });
    saveCache(LISTS_FILE, "lists", lists, MAX_CACHED_LISTS);
  }
  const { issues, labels, detailResult, project } = loaded;

  const details = loadCache(DETAILS_FILE, "entries");
  const shown = {};
  const selected = asked && issues.find((issue) => issue.id === asked.id);
  if (selected && detailResult) {
    const made = detail(detailResult, selected);
    // Only a loaded detail is kept: a failed one asks again next time.
    if (made.kind === "detail") store(details, selected.id, { updatedAt: selected.updatedAt || "", detail: made });
    shown[selected.id] = made;
  }
  saveCache(DETAILS_FILE, "entries", details, MAX_CACHED_DETAILS);
  // Cached details of unchanged issues, while they fit: the rest load again when selected.
  let matching = issues.filter((issue) => matches(issue, query.text) && (!project || hasLabel(issue, query.label)) && (!query.hasSession || sessionOn(issue, query)));
  let budget = DETAIL_BUDGET;
  if (project) {
    // A long prompt is in every row: a long list keeps the rows that fit.
    let used = 0;
    const fitting = matching.findIndex((issue) => (used += utf8Length(JSON.stringify(row(issue, query, {})))) > TREE_BUDGET);
    if (fitting >= 0) {
      project.notes = [...project.notes, `Only the first ${fitting} of ${matching.length} issues fit, because of the length of this panel's prompts.`];
      matching = matching.slice(0, fitting);
    }
    budget = Math.min(budget, TREE_BUDGET - used);
  }
  for (const issue of matching) {
    const entry = details.entries[issue.id];
    if (shown[issue.id] || !entry || entry.updatedAt !== (issue.updatedAt || "") || !entry.detail) continue;
    const size = utf8Length(JSON.stringify(project ? { ...entry.detail, actions: actions(issue, query) } : entry.detail));
    if (size > budget) continue;
    budget -= size;
    shown[issue.id] = entry.detail;
  }

  const bar = toolbar(query, labels, project);
  // The tab's badge counts what was fetched, not what the filter shows. A full page may hide more.
  const badge = countBadge(issues, query, project);
  if (matching.length === 0) {
    const message = [emptyMessage(query), ...(project ? project.notes : [])].join(" ");
    return tree(bar, badge, empty("checkmark.circle", "No Issues", message));
  }
  return tree(bar, badge, project ? projectList(matching, query, shown, project) : list(matching, query, shown));
}

// The issues of a search or a repository: `{issues, labels, detailResult, entry}` (`entry` when fetched), or `{tree}` when
// there is nothing to list.
function loadIssues(query, asked, listed) {
  const commands = [];
  if (!listed) {
    commands.push(["gh", ...issuesArguments(query)]);
    if (labelArguments(query)) commands.push(["gh", ...labelArguments(query)]);
  }
  if (asked) commands.push(["gh", ...viewArguments(query, asked)]);
  const results = percolator.runAll(commands);
  const issuesResult = listed ? { output: listed.issues } : gh(results.shift());
  const labelsResult = listed ? (listed.labels == null ? null : { output: listed.labels }) : labelArguments(query) ? gh(results.shift()) : null;
  const detailResult = asked ? gh(results.shift()) : null;
  if (issuesResult.output == null) return { tree: failure(issuesResult, toolbar(query, [])) };
  const parsed = parseIssues(issuesResult.output, query.scope === "repo" ? query.repo : null);
  if (!parsed) return { tree: tree(toolbar(query, []), null, error("Couldn't Load Issues", "gh printed something that isn't a list of issues.")) };
  const sort = SORTS.find((s) => s.value === query.sort);
  const issues = parsed.sort((a, b) => compare(sort.key(b), sort.key(a)) || compare(b.updatedAt || "", a.updatedAt || "") || compare(a.id, b.id));
  const labelsText = labelsResult && labelsResult.output != null ? labelsResult.output : null;
  const labels = parseLabels(labelsText) || issues.flatMap((issue) => issue.labels);
  return { issues, labels, detailResult, entry: listed ? null : { issues: issuesResult.output, labels: labelsText } };
}

// What to show when gh gave no list.
function failure(result, bar) {
  if (result.missing) {
    return tree(null, null, empty("exclamationmark.triangle", "GitHub CLI Not Found",
      "My issues reads GitHub with the gh command. Install it, then sign in with gh auth login.",
      button("Get GitHub CLI", "safari", { verb: "open.url", url: INSTALL_URL })));
  }
  if (result.signedOut) {
    return tree(null, null, empty("person.crop.circle.badge.questionmark", "Sign In to GitHub",
      "The gh command isn't signed in. Sign in, then refresh this tab.",
      button("Sign In", "terminal", { verb: "terminal.run", command: "gh auth login", terminal: "GitHub Sign-In" })));
  }
  if (result.noPermission) {
    return tree(bar, null, empty("lock", "Allow Reading Projects",
      "The gh command isn't allowed to read your GitHub projects. Allow it, then refresh this tab.",
      button("Allow", "terminal", { verb: "terminal.run", command: PROJECT_PERMISSION, terminal: "GitHub Projects" })));
  }
  return tree(bar, null, error("Couldn't Load Issues", result.failed));
}

function countBadge(issues, query, project) {
  if (project) {
    const open = issues.filter((issue) => issue.isOpen).length;
    return open > 0 ? { text: project.more ? `${open}+` : `${open}`, role: "info" } : null;
  }
  if (query.state !== "open" || issues.length === 0) return null;
  return { text: issues.length >= LIMIT ? `${LIMIT}+` : `${issues.length}`, role: "info" };
}

function hasLabel(issue, label) {
  return !label || issue.labels.some((l) => l.name === label);
}

// The filter: every word appears somewhere in the issue's title, number, repository, author or labels, ignoring case.
function matches(issue, text) {
  if (!text) return true;
  const haystack = [issue.title, `#${issue.number}`, issue.repo, issue.author || "", ...issue.labels.map((l) => l.name)].join(" ").toLowerCase();
  return text.toLowerCase().split(/\s+/).filter(Boolean).every((word) => haystack.includes(word));
}

// MARK: - Query

// The toolbar values in force. "This Repo" needs the session's repository on github.com: gh reaches another host only
// once signed in there, and an SSH alias isn't a host.
function readQuery(input) {
  const state = object(input.state);
  const repo = githubRepo(object(input.context).repo);
  let scope = SCOPES.some((s) => s.value === state.scope) ? state.scope : "assigned";
  if (scope === "repo" && !repo) scope = "assigned";
  const isProject = scope === "project"; // its view decides the state and the order
  const sorts = isProject ? [] : sortsFor(scope);
  return {
    scope,
    repo,
    sort: sorts.some((s) => s.value === state.sort) ? state.sort : "updated",
    state: isProject ? "all" : STATES.some((s) => s.value === state.state) ? state.state : "open",
    view: typeof state.view === "string" && state.view !== "" ? state.view : null,
    label: typeof state.label === "string" && state.label !== "" ? state.label : null,
    text: typeof state.query === "string" && state.query.trim() !== "" ? state.query : null,
    hasSession: state.hasSession === true,
    sessions: sessionsByIssue(object(input.context).workItems),
    props: object(input.props),
  };
}

// The session to show for each issue, by the issue's address in lower case (GitHub ignores case; Percolator already made
// the addresses canonical). Percolator lists live sessions only, most recently active first: the first of an issue is its.
function sessionsByIssue(workItems) {
  const sessions = new Map();
  for (const entry of Array.isArray(workItems) ? workItems : []) {
    const { url, session } = object(entry);
    if (typeof url !== "string" || typeof session !== "string") continue;
    if (!sessions.has(url.toLowerCase())) sessions.set(url.toLowerCase(), session);
  }
  return sessions;
}

function sessionOn(issue, query) {
  return query.sessions.get(issue.url.toLowerCase());
}

function sortsFor(scope) {
  return SORTS.filter((s) => !s.searchOnly || scope !== "repo");
}

// Names a fetched list in the cache: what was asked of GitHub.
function listKey(query) {
  return (query.scope === "project" ? ["project", query.view || `of ${query.repo || ""}`] : issuesArguments(query)).join("\u001f");
}

function issuesArguments(query) {
  if (query.scope === "repo") {
    const args = ["issue", "list", "-R", `${HOST}/${query.repo}`, "--state", query.state, "--limit", `${LIMIT}`, "--json", LIST_FIELDS];
    if (query.label) args.push("--label", query.label);
    return args;
  }
  const scope = SCOPES.find((s) => s.value === query.scope);
  const args = ["search", "issues", scope.flag, "@me"];
  if (query.state !== "all") args.push("--state", query.state);
  args.push("--limit", `${LIMIT}`, "--sort", "updated", "--json", SEARCH_FIELDS);
  if (query.label) args.push("--label", query.label);
  return args;
}

function labelArguments(query) {
  return query.scope === "repo" ? ["label", "list", "-R", `${HOST}/${query.repo}`, "--limit", `${LIMIT}`, "--json", "name,color"] : null;
}

function viewArguments(query, ref) {
  return ["issue", "view", `${ref.number}`, "-R", `${HOST}/${ref.repo}`, "--json", VIEW_FIELDS];
}

// `owner/repo` of a github.com remote (https, ssh or scp-style), else null.
function githubRepo(remote) {
  if (typeof remote !== "string") return null;
  const text = remote.trim();
  let host;
  let path;
  const url = text.match(/^[a-z+]+:\/\/(?:[^@/]*@)?([^/:?#]+)(?::\d+)?(\/[^?#]*)?/i);
  if (url) {
    [, host, path] = url;
  } else {
    const scp = text.match(/^(?:[^@/:]*@)?([^/:]+):([^?#]*)/);
    if (!scp) return null;
    [, host, path] = scp;
  }
  if (host.toLowerCase() !== HOST) return null;
  const repo = (path || "").replace(/^\/+|\/+$/g, "").replace(/\.git$/i, "");
  return isRepo(repo) ? repo : null;
}

// `owner/repo`: two segments of letters, digits, `-`, `_`, `.`; never `.`/`..` or a leading `-`.
function isRepo(text) {
  const segments = text.split("/");
  return segments.length === 2 && segments.every((s) => /^[A-Za-z0-9_.-]{1,100}$/.test(s) && s !== "." && s !== ".." && !s.startsWith("-"));
}

// A row id read back from stdin (`owner/repo#n`), checked before it reaches gh; else null.
function issueRef(id) {
  if (typeof id !== "string") return null;
  const match = id.match(/^(.+)#([0-9]{1,9})$/);
  if (!match || !isRepo(match[1]) || Number(match[2]) <= 0) return null;
  return { repo: match[1], number: Number(match[2]), id };
}

// MARK: - gh

// One gh run as the panel reads it: `{output}` (stdout), `{missing}`, `{signedOut}` or `{failed: "why"}`.
function gh(result) {
  if (result.status === 0) return { output: result.stdout };
  if (result.status === 127) return { missing: true }; // /usr/bin/env didn't find it
  if (result.status === 4 || result.stderr.includes("gh auth login")) return { signedOut: true };
  const line = result.stderr.split(/\r?\n/).map((l) => l.trim()).filter((l) => l !== "").pop();
  return { failed: line ? line.slice(0, MAX_MESSAGE) : `gh exited with status ${result.status}` };
}

// gh's JSON list of issues (`search issues` or `issue list`, which doesn't name the repository); null when it isn't one.
function parseIssues(text, repo) {
  const entries = parse(text);
  if (!Array.isArray(entries)) return null;
  return entries.flatMap((entry) => {
    const e = object(entry);
    const name = object(e.repository).nameWithOwner || repo;
    if (!Number.isInteger(e.number) || typeof e.title !== "string" || typeof e.url !== "string" || typeof name !== "string") return [];
    return [{
      repo: name,
      number: e.number,
      id: `${name}#${e.number}`,
      title: e.title,
      url: e.url,
      author: typeof object(e.author).login === "string" ? e.author.login : null,
      isOpen: String(e.state).toLowerCase() !== "closed",
      updatedAt: typeof e.updatedAt === "string" ? e.updatedAt : null,
      createdAt: typeof e.createdAt === "string" ? e.createdAt : null,
      comments: Number.isInteger(e.commentsCount) ? e.commentsCount : 0,
      labels: parseLabels(e.labels) || [],
    }];
  });
}

// `[{name, color}]` from gh JSON (text or parsed); null when it isn't a list.
function parseLabels(value) {
  const entries = typeof value === "string" ? parse(value) : value;
  if (!Array.isArray(entries)) return null;
  return entries.filter((l) => typeof object(l).name === "string").map((l) => ({ name: l.name, color: l.color }));
}

// MARK: - Project views

// GitHub gives a view's filter, sort, grouping and visible fields, but its items only in board order: the filter goes back
// as the items' query, exactly as written, and the sort and groups are applied here. `gh project` knows no views and
// leaves out issue fields, so all of it is GraphQL.
const VIEWS_FIELDS = `
  viewer { projectsV2(first: 100, query: "is:open", orderBy: {field: NUMBER, direction: DESC}) { nodes {
    id title closed views(first: 50) { nodes { id name filter } }
  } } }`;
const VIEWS_QUERY = `query {${VIEWS_FIELDS}
}`;
// Also the projects linked to the session's repository: one of them is the best first view.
const VIEWS_AND_LINKED_QUERY = `query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) { projectsV2(first: 20) { nodes { id } } }${VIEWS_FIELDS}
}`;
// A field such as Priority is the project's own or an issue field (ProjectV2ItemIssueFieldValue): both are asked for.
const ITEMS_QUERY = `query($view: ID!, $project: ID!, $filter: String, $after: String) {
  view: node(id: $view) { ... on ProjectV2View {
    sortByFields(first: 10) { nodes { direction field { ...Config } } }
    groupByFields(first: 1) { nodes { ...Config } }
    verticalGroupByFields(first: 1) { nodes { ...Config } }
    fields(first: 50) { nodes { ...Config } }
  } }
  project: node(id: $project) { ... on ProjectV2 { items(first: 100, query: $filter, after: $after) {
    totalCount pageInfo { hasNextPage endCursor }
    nodes {
      content { __typename ... on Issue {
        number title url state createdAt updatedAt closedAt author { login } repository { nameWithOwner } comments { totalCount }
        issueType { name } parent { title } milestone { title } assignees(first: 10) { nodes { login } } labels(first: 20) { nodes { name color } }
      } }
      fieldValues(first: 50) { nodes {
        ... on ProjectV2ItemFieldSingleSelectValue { field { ...FieldID } option: name color optionId }
        ... on ProjectV2ItemFieldIterationValue { field { ...FieldID } title startDate }
        ... on ProjectV2ItemFieldNumberValue { field { ...FieldID } number }
        ... on ProjectV2ItemFieldDateValue { field { ...FieldID } date }
        ... on ProjectV2ItemFieldTextValue { field { ...FieldID } text }
        ... on ProjectV2ItemIssueFieldValue { field { ...FieldID } issueFieldValue {
          ... on IssueFieldSingleSelectValue { option: value color optionId field { ... on IssueFieldSingleSelect { options { id name } } } }
          ... on IssueFieldNumberValue { number: value }
          ... on IssueFieldDateValue { date: value }
          ... on IssueFieldTextValue { text: value }
        } }
      } }
    }
  } } }
}
fragment Config on ProjectV2FieldConfiguration {
  ... on ProjectV2FieldCommon { id name dataType } ... on ProjectV2SingleSelectField { options { id name } }
}
fragment FieldID on ProjectV2FieldConfiguration { ... on ProjectV2FieldCommon { id } }`;
// GitHub's option colours, by name.
const OPTION_TINTS = {
  GRAY: "#59636E", BLUE: "#0969DA", GREEN: "#1A7F37", YELLOW: "#9A6700", ORANGE: "#BC4C00", RED: "#CF222E", PINK: "#BF3989", PURPLE: "#8250DF",
};

// The issues of the chosen view (until one is chosen, `defaultView`), as `loadIssues` answers, plus `project`: `{views,
// view, notes, more}`. The cached entry holds the finished list: already sorted, each issue with its group and fields.
function loadProject(query, asked, listed) {
  const kept = listed ? object(listed.project) : {};
  let project = Array.isArray(kept.issues) && Array.isArray(kept.views) && Array.isArray(kept.notes) ? kept : null;
  const fetched = !project;
  if (!project) {
    const [owner, name] = (query.repo || "").split("/");
    const viewsResult = query.repo ? graphql({ owner, name }, VIEWS_AND_LINKED_QUERY) : graphql({}, VIEWS_QUERY);
    const projects = object(object(object(viewsResult.data).viewer).projectsV2).nodes;
    if (!Array.isArray(projects)) return { tree: failure(viewsResult, toolbar(query, [])) };
    const found = projects.map(object).filter((p) => p.closed !== true)
      .flatMap((p) => nodes(p.views).map((v) => ({ id: v.id, project: p.id, projectTitle: `${p.title}`, title: `${p.title} › ${v.name}`, filter: v.filter || "" })));
    const views = found.map(({ id, title }) => ({ id, title }));
    if (!found.length) return { tree: tree(toolbar(query, []), null, empty("tray", "No Projects", "You have no open GitHub projects of your own.")) };
    const view = query.view ? found.find((v) => v.id === query.view) : defaultView(found, object(viewsResult.data.repository).projectsV2, name);
    if (!view) {
      return { tree: tree(toolbar(query, [], { views, view: query.view }), null, empty("questionmark.folder", "View Not Found",
        "The view you chose was deleted, or its project was closed or deleted. Choose another view.")) };
    }
    const made = fetchView(view);
    if (!made.issues) return { tree: failure(made, toolbar(query, [], { views, view: view.id })) };
    project = { views, view: view.id, title: view.title, ...made };
  }
  const detailResult = asked ? gh(percolator.run(["gh", ...viewArguments(query, asked)])) : null;
  return { issues: project.issues, labels: project.issues.flatMap((i) => i.labels), detailResult, project, entry: fetched ? { project } : null };
}

// The first view of the session's own project: one linked to its repository, else one named after it, else GitHub's first.
function defaultView(views, linked, repoName) {
  const ids = nodes(linked).map((p) => p.id);
  return views.find((v) => ids.includes(v.project))
    || views.find((v) => repoName && v.projectTitle.toLowerCase() === repoName.toLowerCase())
    || views[0];
}

const NOT_A_VIEW = { failed: "gh printed something that isn't a project view." };

// `{issues, notes, more}` of a view, or a failed `gh` result: a page that fails fails the list, never shortens it.
function fetchView(view) {
  const items = [];
  let config = null;
  let after = null;
  let total = 0;
  let withheld = null;
  for (let page = 0; page < PROJECT_PAGES; page += 1) {
    const result = graphql({ ...(after ? { after } : {}), view: view.id, project: view.project, filter: view.filter }, ITEMS_QUERY);
    const { view: viewConfig, project } = object(result.data);
    const connection = object(object(project).items);
    if (!Array.isArray(connection.nodes) || !viewConfig) return result;
    config = config || viewConfig;
    withheld = withheld || result.error;
    items.push(...connection.nodes.map(object));
    total = connection.totalCount;
    const { hasNextPage, endCursor } = object(connection.pageInfo);
    after = hasNextPage === true && typeof endCursor === "string" ? endCursor : null;
    if (!after) break;
  }

  const notes = after ? [`This view has more than fits here: these are among its first ${items.length} of ${total} items.`] : [];
  if (withheld) notes.push(`GitHub left something out of this view: ${withheld}`);
  const sorts = [];
  for (const sort of nodes(config.sortByFields)) {
    const field = object(sort.field);
    if (!isSupported(field)) {
      // The fields after it only order what it leaves equal: without it they would mislead.
      notes.push(`Sorting by ${field.name} isn't supported: ${sorts.length ? "issues it would order" : "issues"} keep the project's own order.`);
      break;
    }
    sorts.push({ field, descending: sort.direction === "DESC" });
  }
  let group = nodes(config.groupByFields)[0] || nodes(config.verticalGroupByFields)[0] || null; // a board's columns
  if (group && !isSupported(group)) {
    notes.push(`Grouping by ${group.name} isn't supported.`);
    group = null;
  }
  const badgeFields = nodes(config.fields).filter((f) => f.dataType === "SINGLE_SELECT");

  // An issue that moved while the pages were read can be on two of them.
  const byID = new Map();
  for (const item of items) {
    const issue = projectIssue(item);
    if (issue && !byID.has(issue.id)) byID.set(issue.id, { issue, item });
  }
  const entries = [...byID.values()].map(({ issue, item }) => {
    const value = group && fieldValue(group, item);
    const fields = badgeFields.map((f) => fieldValue(f, item)).filter(Boolean)
      .map((v) => (OPTION_TINTS[v.color] ? { text: v.text, tint: OPTION_TINTS[v.color] } : { text: v.text }));
    return {
      issue: { ...issue, fields, ...(group ? { group: value ? value.text : null } : {}) },
      groupKey: value ? (value.day || value.key) : null,
      keys: sorts.map((s) => (fieldValue(s.field, item) || { key: null }).key),
    };
  });
  const groupSort = group && sorts.find((s) => s.field.id === group.id);
  entries.sort((a, b) => {
    if (group) {
      const order = compareKeys(a.groupKey, b.groupKey, Boolean(groupSort && groupSort.descending));
      if (order) return order;
    }
    for (let n = 0; n < sorts.length; n += 1) {
      const order = compareKeys(a.keys[n], b.keys[n], sorts[n].descending);
      if (order) return order;
    }
    return 0; // the board's order: sorting is stable
  });
  return { issues: entries.map((e) => e.issue), groupName: group ? group.name : null, notes, more: after !== null };
}

// One GraphQL call: how it failed as `gh` says it (`{noPermission}` included), with the answer's `data` when there is any.
// gh also fails when GitHub answers in part, such as for an item whose organization wants another sign-in: then `data`
// and `error`. Variables go as raw strings (`-f`), so a filter starting with `@` is never read as a file.
function graphql(variables, query) {
  const fields = Object.entries({ ...variables, query }).flatMap(([name, value]) => ["-f", `${name}=${value}`]);
  const result = percolator.run(["gh", "api", "graphql", "--hostname", HOST, ...fields]);
  const { data, errors } = object(parse(result.stdout));
  if (result.status === 0) return { ...NOT_A_VIEW, data };
  if (/read:project|INSUFFICIENT_SCOPES/.test(result.stderr + JSON.stringify(errors || ""))) return { noPermission: true };
  const answer = gh(result);
  return { ...answer, data, error: answer.failed };
}

// An item's issue, as `parseIssues` makes them; null for a draft, a pull request or one you can't see.
function projectIssue(item) {
  const content = object(item.content);
  if (content.__typename !== "Issue") return null;
  const issue = { ...content, commentsCount: object(content.comments).totalCount, labels: nodes(content.labels) };
  return parseIssues(JSON.stringify([issue]), null)[0] || null;
}

// How a field of each supported type reads on an item: `{text, key}`, `key` ordering it (a number, or text compared
// naturally); null when empty. A time also gives its `day`, which is what groups it.
const FIELD_VALUES = {
  SINGLE_SELECT: (value, content, field) => {
    if (typeof value.option !== "string") return null;
    // An issue field's options come with its values; the project lists none for it.
    const own = Array.isArray(field.options) && field.options.length ? field.options : object(value.field).options;
    const options = (Array.isArray(own) ? own : []).map(object);
    let key = options.findIndex((o) => o.id === value.optionId);
    if (key < 0) key = options.findIndex((o) => o.name === value.option);
    return { text: value.option, key: key < 0 ? options.length : key, color: value.color };
  },
  ITERATION: (value) => (typeof value.startDate === "string" ? { text: `${value.title}`, key: value.startDate } : null),
  NUMBER: (value) => (typeof value.number === "number" ? { text: `${value.number}`, key: value.number } : null),
  DATE: (value) => day(value.date),
  TEXT: (value) => words(value.text),
  TITLE: (_, content) => words(content.title),
  REPOSITORY: (_, content) => words(object(content.repository).nameWithOwner),
  ASSIGNEES: (_, content) => words(nodes(content.assignees).map((a) => a.login).join(", ")),
  MILESTONE: (_, content) => words(object(content.milestone).title),
  ISSUE_TYPE: (_, content) => words(object(content.issueType).name),
  PARENT_ISSUE: (_, content) => words(object(content.parent).title),
  CREATED: (_, content) => day(content.createdAt),
  UPDATED: (_, content) => day(content.updatedAt),
  CLOSED: (_, content) => day(content.closedAt),
};

function isSupported(field) {
  return Object.hasOwn(FIELD_VALUES, `${field.dataType}`);
}

function fieldValue(field, item) {
  const value = object(nodes(item.fieldValues).find((v) => object(v.field).id === field.id));
  // An issue field's value sits one level down, under the project field that shows it.
  return FIELD_VALUES[field.dataType](value.issueFieldValue ? object(value.issueFieldValue) : value, object(item.content), field);
}

function words(text) {
  return typeof text === "string" && text !== "" ? { text, key: text } : null;
}

function day(date) {
  return typeof date === "string" && date !== "" ? { text: date.slice(0, 10), key: date, day: date.slice(0, 10) } : null;
}

// An empty value goes last, whatever the direction.
function compareKeys(a, b, descending) {
  if (a === null || b === null) return a === b ? 0 : a === null ? 1 : -1;
  const order = typeof a === "number" && typeof b === "number" ? a - b : `${a}`.localeCompare(`${b}`, undefined, { numeric: true, sensitivity: "base" });
  return descending ? -order : order;
}

// A connection's nodes that are objects.
function nodes(connection) {
  const list = object(connection).nodes;
  return Array.isArray(list) ? list.filter((n) => n && typeof n === "object") : [];
}

// One section per value of the field the view is grouped by, else one named after the view.
function projectList(issues, query, details, project) {
  const groups = new Map();
  for (const issue of issues) {
    const title = !project.groupName ? project.title : issue.group == null ? `No ${project.groupName}` : issue.group;
    const id = project.groupName && issue.group == null ? "none" : `group:${title}`;
    if (!groups.has(id)) groups.set(id, { id, title, rows: [] });
    groups.get(id).rows.push(row(issue, query, details));
  }
  const result = { kind: "list", selection: "single", sections: [...groups.values()] };
  if (project.notes.length) result.header = [{ kind: "detail", text: project.notes.join("\n") }];
  return result;
}

// The view picker, once the views are known. A chosen view that is gone stays, so the picker shows what was chosen.
function viewPicker(project) {
  if (!project) return [];
  const options = project.views.map((v) => ({ value: v.id, title: v.title }));
  if (!options.some((o) => o.value === project.view)) options.unshift({ value: project.view, title: "Deleted View" });
  return [{ kind: "picker", id: "view", title: "Project View", value: project.view, options }];
}

// MARK: - Tree

function tree(toolbar, badge, body) {
  const result = { panelAPI: 1, body };
  if (toolbar) result.toolbar = toolbar;
  if (badge) result.badge = badge;
  return result;
}

function toolbar(query, labels, project) {
  const names = [...new Set([...labels.map((l) => l.name), ...(query.label ? [query.label] : [])])]
    .sort((a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: "base" }));
  return [
    { kind: "segmented", id: "scope", title: "Issues", value: query.scope,
      options: SCOPES.filter((s) => s.value !== "repo" || query.repo).map((s) => ({ value: s.value, title: s.title })) },
    ...(query.scope === "project" ? viewPicker(project) : [{ kind: "picker", id: "state", title: "State", value: query.state, options: STATES }]),
    { kind: "picker", id: "label", title: "Label", value: query.label || "",
      options: [{ value: "", title: "All Labels" }, ...names.map((n) => ({ value: n, title: n }))] },
    ...(query.scope === "project" ? [] : [{ kind: "picker", id: "sort", title: "Sort", value: query.sort,
      options: sortsFor(query.scope).map((s) => ({ value: s.value, title: s.title })) }]),
    { kind: "toggle", id: "hasSession", title: "With Session", symbol: "bubble.left.and.bubble.right", value: query.hasSession },
    { kind: "spacer" },
    { kind: "search", id: "query", placeholder: "Filter", ...(query.text ? { value: query.text } : {}) },
  ];
}

function emptyMessage(query) {
  if (query.label || query.text || query.hasSession) return "No issues match these filters.";
  const state = query.state === "all" ? "" : `${query.state} `;
  return SCOPES.find((s) => s.value === query.scope).empty.replace("{state}", state);
}

// One section per repository, placed where its first issue falls in the chosen sort; "This Repo" is one section named after it.
function list(issues, query, details) {
  const sections = [];
  if (query.scope === "repo") {
    sections.push({ id: "issues", title: query.repo, rows: issues.map((i) => row(i, query, details)) });
  } else {
    const byRepo = new Map();
    for (const issue of issues) {
      if (!byRepo.has(issue.repo)) byRepo.set(issue.repo, []);
      byRepo.get(issue.repo).push(issue);
    }
    for (const [repo, rows] of byRepo) sections.push({ id: repo, title: repo, rows: rows.map((i) => row(i, query, details)) });
  }
  return { kind: "list", selection: "single", sections };
}

function row(issue, query, details) {
  const result = {
    id: issue.id,
    title: issue.title,
    subtitle: [`#${issue.number}`, issue.author].filter(Boolean).join(" · "),
    icon: issue.isOpen ? { symbol: "smallcircle.filled.circle", role: "success" } : { symbol: "checkmark.circle", role: "merged" },
    actions: actions(issue, query),
  };
  const labels = issue.labels.map((l) => (tint(l.color) ? { text: l.name, tint: tint(l.color) } : { text: l.name }));
  const badges = [...(issue.fields || []), ...labels].slice(0, MAX_BADGES);
  if (sessionOn(issue, query)) badges.unshift({ text: "Session", role: "info" });
  if (badges.length) result.badges = badges;
  const accessories = [];
  // The date the list is sorted by: created under Created, else updated.
  const date = query.sort === "created" ? issue.createdAt : issue.updatedAt;
  if (date) accessories.push({ kind: "date", value: date });
  if (issue.comments > 0) accessories.push({ kind: "count", value: issue.comments, symbol: "bubble.left" });
  if (accessories.length) result.accessories = accessories;
  // A detail is cached without its buttons: they carry this tab's props, never the tab's that fetched it.
  const shown = details[issue.id];
  if (shown) result.detail = shown.kind === "detail" ? { ...shown, actions: actions(issue, query) } : shown;
  else result.lazyDetail = true;
  return result;
}

// Open first: double-click and Return run the first action.
function actions(issue, query) {
  const prompt = typeof query.props.prompt === "string" && query.props.prompt !== "" ? query.props.prompt : DEFAULT_PROMPT;
  const ask = typeof query.props.askPrompt === "string" && query.props.askPrompt !== "" ? query.props.askPrompt : DEFAULT_ASK_PROMPT;
  const session = sessionOn(issue, query);
  return [
    button("Open in Browser", "safari", { verb: "open.url", url: issue.url }),
    session
      ? button("Show Session", "arrow.right.circle", { verb: "session.open", session })
      : button("Start Session", "plus.bubble", {
        verb: "session.create", remote: `https://${HOST}/${issue.repo}`, prompt: fill(prompt, issue), autoName: true, issue: issue.url,
      }),
    button("Ask Agent", "bubble.left", { verb: "agent.prompt", text: fill(ask, issue) }),
    button("Insert Reference", "text.insert", { verb: "composer.insert", text: `${issue.repo}#${issue.number} ${issue.url}` }),
  ];
}

// `{n}`, `{repo}`, `{title}`, `{url}` replaced in one pass (a title holding `{url}` stays as written); other braces stay.
function fill(template, issue) {
  const values = { n: `${issue.number}`, repo: issue.repo, title: issue.title, url: issue.url };
  return template.replace(/\{(n|repo|title|url)\}/g, (_, name) => values[name]);
}

function detail(result, issue) {
  const view = result.output != null ? parse(result.output) : null;
  if (!view || typeof view !== "object" || Array.isArray(view)) {
    return error("Couldn't Load the Issue", result.failed || "gh couldn't show this issue.");
  }
  const isOpen = String(view.state).toLowerCase() !== "closed";
  const fields = [{ label: "State", value: isOpen ? "Open" : "Closed", role: isOpen ? "success" : "merged" }];
  if (typeof object(view.author).login === "string") fields.push({ label: "Author", value: view.author.login });
  const assignees = (Array.isArray(view.assignees) ? view.assignees : []).map((a) => object(a).login).filter((l) => typeof l === "string");
  fields.push({ label: "Assignees", value: assignees.length ? assignees.join(", ") : "None" });
  const milestone = object(view.milestone).title;
  if (typeof milestone === "string" && milestone !== "") fields.push({ label: "Milestone", value: milestone });
  if (typeof view.createdAt === "string") fields.push({ label: "Created", value: view.createdAt, format: "date" });
  if (typeof view.updatedAt === "string") fields.push({ label: "Updated", value: view.updatedAt, format: "date" });
  const body = (typeof view.body === "string" ? view.body : "").trim();
  const characters = Array.from(body);
  const text = body === "" ? "No description." : characters.length > MAX_BODY ? characters.slice(0, MAX_BODY).join("") + "…" : body;
  return {
    kind: "detail",
    title: typeof view.title === "string" ? view.title : issue.title,
    subtitle: issue.id,
    fields,
    text,
  };
}

function button(title, symbol, action) {
  return { title, symbol, action };
}

function empty(symbol, title, message, action) {
  return action ? { kind: "empty", symbol, title, message, action } : { kind: "empty", symbol, title, message };
}

function error(title, message) {
  return { kind: "error", title, message, retry: true };
}

// `#RRGGBB` from a GitHub colour (`d73a4a`), else null.
function tint(color) {
  return typeof color === "string" && /^[0-9a-f]{6}$/i.test(color) ? `#${color.toUpperCase()}` : null;
}

// MARK: - Cache

// Lists and details live in the panel's cache folder, shared by every tab of this panel on the host, so entries are
// kept by recency (`seq`), never dropped for not being listed by one run. Unreadable files read as empty.

function loadCache(file, field) {
  const root = object(parse(percolator.cache.read(file)));
  return { next: Number.isInteger(root.next) ? root.next : 0, entries: object(root[field]) };
}

function store(cache, key, value) {
  cache.entries[key] = { ...value, seq: cache.next };
  cache.next += 1;
}

function saveCache(file, field, cache, keep) {
  const newest = Object.entries(cache.entries).sort(([, a], [, b]) => (b.seq || 0) - (a.seq || 0)).slice(0, keep);
  percolator.cache.write(file, JSON.stringify({ next: cache.next, [field]: Object.fromEntries(newest) }));
}

// MARK: - Helpers

function object(value) {
  return value && typeof value === "object" && !Array.isArray(value) ? value : {};
}

function parse(text) {
  if (typeof text !== "string") return null;
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

function compare(a, b) {
  return a < b ? -1 : a > b ? 1 : 0;
}

function utf8Length(text) {
  let bytes = 0;
  for (const character of text) {
    const code = character.codePointAt(0);
    bytes += code < 0x80 ? 1 : code < 0x800 ? 2 : code < 0x10000 ? 3 : 4;
  }
  return bytes;
}
