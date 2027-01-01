// My issues: GitHub issues assigned to you, created by you or mentioning you across GitHub, the session's own
// repository's, or those a saved GitHub Project view shows, read with the gh command. Rows open the issue, start a session on it or show the one it has, ask the session's agent about it
// or insert a reference; selecting a row loads the issue's body, status, fields and comments.
//
// Runs on Percolator's script runner (`percolator-panels`): `render(input)` gets the panel's stdin and returns the view
// tree. Customize copies this folder; edit it freely.
"use strict";

const LIMIT = 100; // issues per run (gh's --limit)
const PAGE = 100; // items, GitHub's largest page
const PROJECT_PAGES = 3;
const MAX_DEPTH = 8; // levels of rows a panel's list nests
const MAX_SUB_ISSUES = 300; // sub-issues loaded beyond those the view lists
const SUB_ISSUES_CALLS = 6; // at once: more would wait for each other, each with its own time
const SUB_ISSUES_SECONDS = 25; // for loading them, all levels together: the list never waits longer
const MAX_BADGES = 6;
const MAX_BODY = 20000; // characters of an issue's body shown
const MAX_COMMENTS = 30; // an issue's latest comments shown
const MAX_COMMENT = 4000; // characters of one comment shown
const MAX_THREAD = 80 * 1024; // bytes of a body with its comments: earlier comments that don't fit are left out
const DETAIL_VERSION = 3; // of a cached detail: raise it when a detail says more, so kept ones load again
const MAX_MESSAGE = 300; // characters of a gh error shown
const MAX_CACHED_DETAILS = 50;
const DETAIL_BUDGET = 256 * 1024; // bytes of cached details one tree carries beyond the selected row's
const TREE_BUDGET = 900 * 1024; // bytes of a project's rows and cached details: Percolator refuses a tree over 1 MiB
const MAX_CACHED_LISTS = 8;
const LIST_FRESH_MS = 5 * 60 * 1000; // a toolbar change reuses a list this young instead of fetching again
const DETAILS_FILE = "details.json";
const LISTS_FILE = "lists.json";
const VIEWS_TIMEOUT = 8; // seconds an issue list waits for the project views
const VIEWS_FILE = "views.json"; // the project views the source menu offers, as last fetched
const LAST_FILE = "last-list"; // the list the last run showed, so a filter-only change is known
const OWED_FILE = "refresh-owed"; // the old list shown last, until a refresh: the run that said so may have been cut short
const INSTALL_URL = "https://cli.github.com/";
// What GraphQL is asked of every issue listed, and what nests it.
const ISSUE_FIELDS = `number title url state createdAt updatedAt closedAt author { login } repository { nameWithOwner } comments { totalCount }
        labels(first: 20) { nodes { name color } }`;
const HIERARCHY_FIELDS = "id parent { number repository { nameWithOwner } } subIssuesSummary { total completed }";
const DEFAULT_PROMPT = "Work on #{n}: {title}\n{url}";
const DEFAULT_ASK_PROMPT = "Look at GitHub issue {repo}#{n} ({title}): {url}";
const VIEW_FIELDS = "assignees,author,body,createdAt,labels,milestone,number,state,title,updatedAt,url";
const SEARCH_FIELDS = "author,commentsCount,createdAt,labels,number,repository,state,title,updatedAt,url";
const HOST = "github.com";
const ATTACHMENTS = "https://github.com/user-attachments/assets/";
const PROJECT_PERMISSION = "gh auth refresh -s read:project";

const SCOPES = [
  { value: "assigned", title: "Assigned", flag: "--assignee", empty: "No {state}issues are assigned to you." },
  { value: "created", title: "Created", flag: "--author", empty: "You have no {state}issues." },
  { value: "mentioned", title: "Mentioned", flag: "--mentions", empty: "No {state}issues mention you." },
  { value: "repo", title: "This Repo", flag: "--assignee", empty: "This repository has no {state}issues." },
  { value: "project", empty: "This view shows no issues." }, // of the view chosen: the source menu lists the views
];
const STATES = [
  { value: "open", title: "Open" },
  { value: "closed", title: "Closed" },
  { value: "all", title: "All" },
];
// Newest or highest first, sorted here over the fetched list (never gh's --sort), so changing it fetches nothing.
// "This Repo" has no Comments sort.
const SORTS = [
  { value: "updated", title: "Updated", key: (i) => i.updatedAt || "" },
  { value: "created", title: "Created", key: (i) => i.createdAt || "" },
  { value: "number", title: "Number", key: (i) => i.number },
  { value: "comments", title: "Comments", key: (i) => i.comments, searchOnly: true },
];

function render(input) {
  const event = object(input.event);
  if (event.kind === "image") return imageAnswer(event.url);
  const query = readQuery(input);
  const asked = event.kind === "detail" ? issueRef(event.row) : null;

  // Selecting a row or changing the toolbar prints the whole tree again: reuse the list it came from (GitHub's search
  // allows about 30 a minute), so selecting asks gh only for the issue and filtering asks gh nothing. A refresh or a
  // reload fetches again.
  const lists = loadCache(LISTS_FILE, "lists");
  const key = listKey(query);
  const cached = cachedList(lists, query);
  // A list loaded without its hierarchy is shown flat, as an old one, until a refresh loads it.
  const isWhole = !query.hierarchy || !cached || cached.hierarchy === true;
  const fresh = isWhole && cached && typeof cached.at === "number" && Date.now() - cached.at < LIST_FRESH_MS;
  // Only the filter text changed (the last run asked for the same list): it is filtered here, never fetched, however old.
  const sameList = isWhole && percolator.cache.read(LAST_FILE) === key;
  // Only which issues have a session changed: the list is drawn again, however old.
  const onlySessions = event.kind === "refresh" && Array.isArray(event.on) && event.on.length === 1 && event.on[0] === "workItems";
  const reuses = asked || onlySessions || (event.kind === "state" && (fresh || sameList));
  // Opening the tab or going to a list last fetched a while ago shows it as it was, at once: the tree says `stale`, so
  // Percolator refreshes the panel right after.
  const isOld = !reuses && (event.kind === "open" || event.kind === "state");
  const stillOld = !onlySessions && reuses && percolator.cache.read(OWED_FILE) === key;
  let showsOld = Boolean(cached) && (isOld || stillOld);
  let listed = reuses || showsOld ? cached : undefined;
  if (showsOld) percolator.cache.write(OWED_FILE, key);
  else if (!reuses) percolator.cache.write(OWED_FILE, "");
  percolator.cache.write(LAST_FILE, key);
  const load = (from) => (query.scope === "project" ? loadProject(query, asked, from, cached, event.kind === "refresh") : loadIssues(query, asked, from));
  let loaded = load(listed);
  if (listed && (loaded.tree || loaded.entry)) {
    // The cached list couldn't be read.
    showsOld = false;
    listed = undefined;
    if (loaded.tree) loaded = load();
  }
  const notes = [];
  if (loaded.failed && event.kind === "refresh" && cached) {
    // A refresh that failed, such as without a network, keeps the list it would have replaced.
    const old = load(cached);
    if (!old.tree && !old.entry) {
      notes.push(`Couldn't refresh this list: ${loaded.failed}`);
      loaded = old;
      listed = cached;
    }
  }
  if (loaded.tree) {
    // A list that couldn't be fetched again is never reused by a later selection.
    if (!listed && lists.entries[key]) {
      delete lists.entries[key];
      saveCache(LISTS_FILE, "lists", lists, MAX_CACHED_LISTS);
    }
    return loaded.tree;
  }
  // Only details loaded since the list was fetched are reused, so a refresh loads them again: setting an issue field
  // doesn't change the issue's `updatedAt`, so nothing in the list says that a detail is out of date.
  const details = loadCache(DETAILS_FILE, "entries");
  const since = loaded.entry ? details.next : listed.detailsSince;
  if (loaded.entry) {
    store(lists, key, { ...loaded.entry, at: Date.now(), detailsSince: since });
    saveCache(LISTS_FILE, "lists", lists, MAX_CACHED_LISTS);
  }
  const { issues, labels, detailRuns, project } = loaded;
  if (loaded.withheld) notes.push(`GitHub left something out of this list: ${loaded.withheld}`);
  if (project) notes.push(...project.notes);
  else if (isCut(issues)) notes.push(cutNote(query));

  const shown = {};
  const selected = asked && issues.find((issue) => issue.id === asked.id);
  if (selected && detailRuns) {
    const made = detail(detailRuns, selected);
    // Only a detail loaded whole is kept: any other asks again next time.
    if (made.isWhole) store(details, selected.id, { version: DETAIL_VERSION, detail: made.node });
    shown[selected.id] = made.node;
  }
  saveCache(DETAILS_FILE, "entries", details, MAX_CACHED_DETAILS);
  // Cached details, while they fit: the rest load when selected.
  const listing = issues.filter((issue) => query.hierarchy || !issue.isLoaded);
  let matching = listing.filter((issue) => matches(issue, query.text) && (!canNest(query.scope) || hasLabel(issue, query.label)) && (!query.hasSession || sessionOn(issue, query)));
  if (matching.length < listing.length) matching = withParents(matching, listing, query);
  let budget = DETAIL_BUDGET;
  if (project) {
    const fitting = fit(matching, query, notes);
    matching = fitting.issues;
    budget = Math.min(budget, TREE_BUDGET - fitting.used);
  }
  for (const issue of matching) {
    const entry = details.entries[issue.id];
    if (shown[issue.id] || !entry || entry.version !== DETAIL_VERSION || !(entry.seq >= since) || !entry.detail) continue;
    const size = printedSize(shownDetail(entry.detail, issue, query));
    if (size > budget) continue;
    budget -= size;
    shown[issue.id] = entry.detail;
  }

  const bar = toolbar(query, labels, project);
  // The tab's badge counts what was fetched, not what the filter shows. A full page may hide more.
  const badge = countBadge(issues, query, project);
  let body;
  if (matching.length === 0) {
    body = empty("checkmark.circle", "No Issues", [emptyMessage(query), ...notes].join(" "));
  } else {
    body = project ? projectList(matching, query, shown, project) : list(matching, query, shown);
    if (notes.length) body.header = [{ kind: "detail", text: notes.join("\n") }];
  }
  const result = tree(bar, badge, body);
  if (showsOld) result.stale = true;
  return result;
}

// The issues of a search or a repository: `{issues, labels, detailRuns, entry}` (`entry` when fetched), or `{tree}` when
// there is nothing to list (`failed`: why, when asking again may work).
function loadIssues(query, asked, listed) {
  const commands = [];
  // GitHub applies the label, so a labelled issue's parents come only with a second list, of any label.
  const asksParents = query.hierarchy && Boolean(query.label);
  if (!listed) {
    commands.push(["gh", ...issuesArguments(query)]);
    if (labelArguments(query)) commands.push(["gh", ...labelArguments(query)]);
    // For the source menu: its failure is never the list's, and the list never waits long for it.
    commands.push({ argv: viewsCommand(), timeout: VIEWS_TIMEOUT });
    if (asksParents) commands.push(["gh", ...issuesArguments({ ...query, label: null })]);
  }
  if (asked) commands.push(...detailCommands(asked));
  const results = percolator.runAll(commands);
  const issuesResult = listed ? { output: listed.issues, withheld: listed.withheld } : query.scope === "repo" ? repoIssues(results.shift()) : gh(results.shift());
  const labelsResult = listed ? (listed.labels == null ? null : { output: listed.labels }) : labelArguments(query) ? gh(results.shift()) : null;
  if (!listed) learnViews(query, graphqlAnswer(results.shift()));
  const parentsText = listed ? listed.parents : asksParents ? repoIssues(results.shift()).output : null;
  const detailRuns = asked ? results : null; // what is left
  if (issuesResult.output == null) return failed(issuesResult, toolbar(query, []));
  const parsed = parseIssues(issuesResult.output);
  if (!parsed) return { tree: tree(toolbar(query, []), null, error("Couldn't Load Issues", "gh printed something that isn't a list of issues.")) };
  const ids = new Set(parsed.map((issue) => issue.id));
  parsed.push(...(parseIssues(parentsText) || []).filter((issue) => !ids.has(issue.id)).map((issue) => ({ ...issue, isLoaded: true })));
  const sort = SORTS.find((s) => s.value === query.sort);
  const issues = parsed.sort((a, b) => compare(sort.key(b), sort.key(a)) || compare(b.updatedAt || "", a.updatedAt || "") || compare(a.id, b.id));
  const labelsText = labelsResult && labelsResult.output != null ? labelsResult.output : null;
  const labels = parseLabels(labelsText) || issues.flatMap((issue) => issue.labels);
  const { withheld } = issuesResult;
  const entry = { issues: issuesResult.output, labels: labelsText, withheld, parents: parentsText, hierarchy: query.hierarchy };
  return { issues, labels, detailRuns, withheld, entry: listed ? null : entry };
}

// The answer to This Repo's call as `gh search issues` would print it, or how it failed.
function repoIssues(run) {
  const answer = graphqlAnswer(run);
  const connection = object(object(answer.data).repository).issues;
  if (!Array.isArray(object(connection).nodes)) {
    return run.status === 0 ? { failed: "gh printed something that isn't a list of issues." } : answer;
  }
  return { output: JSON.stringify(nodes(connection).map(plainIssue)), withheld: answer.error };
}

// GraphQL's issue in the shape of `gh search issues`.
function plainIssue(content) {
  return { ...content, commentsCount: object(content.comments).totalCount, labels: nodes(content.labels) };
}

// A load that gave no list.
function failed(result, bar) {
  return { tree: failure(result, bar), failed: result.failed };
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
    const open = issues.filter((issue) => issue.isOpen && !issue.isLoaded).length;
    return open > 0 ? { text: project.more ? `${open}+` : `${open}`, role: "info" } : null;
  }
  const count = issues.filter((issue) => !issue.isLoaded).length;
  if (query.state !== "open" || count === 0) return null;
  return { text: isCut(issues) ? `${LIMIT}+` : `${count}`, role: "info" };
}

// Whether a search or a repository may have more issues than were fetched: a full page doesn't say.
function isCut(issues) {
  return issues.filter((issue) => !issue.isLoaded).length >= LIMIT;
}

// What the text, With Session and the list itself leave out then. GitHub applied the state and the label.
function cutNote(query) {
  const order = query.scope === "repo" ? "newest" : "most recently updated"; // as `issuesArguments` asks
  const state = query.state === "all" ? "" : `${query.state} `;
  return `Only the ${LIMIT} ${order} ${state}issues${query.label ? " with this label" : ""} were searched.`;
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

// MARK: - Hierarchy

// Which issue holds which: `parents` (an issue's id to its parent's), `children` (an id to its issues) and `roots`, each in
// the order of `issues`, or in the view's own where groups changed that. An issue whose parent isn't in `issues` is a root, and
// so is one whose parent is below it: a loop in the data never hides an issue.
function nest(issues, query) {
  const ids = new Set(issues.map((issue) => issue.id));
  const parents = new Map();
  const children = new Map();
  const roots = [];
  const isBelow = (id, top) => {
    for (let at = id; at; at = parents.get(at)) if (at === top) return true;
    return false;
  };
  for (const issue of issues) {
    if (!query.hierarchy || !ids.has(issue.parent) || isBelow(issue.parent, issue.id)) {
      roots.push(issue);
      continue;
    }
    parents.set(issue.id, issue.parent);
    if (!children.has(issue.parent)) children.set(issue.parent, []);
    children.get(issue.parent).push(issue);
  }
  for (const siblings of children.values()) siblings.sort((a, b) => (a.order || 0) - (b.order || 0));
  return { ids, parents, children, roots };
}

// `some` of `issues`, with every issue above them.
function withParents(some, issues, query) {
  const { parents } = nest(issues, query);
  const kept = new Set();
  for (const issue of some) for (let at = issue.id; at && !kept.has(at); at = parents.get(at)) kept.add(at);
  return issues.filter((issue) => kept.has(issue.id));
}

// The issues whose rows fit the tree, and the bytes they use: a long prompt is in every row. Those the view lists come
// first, then loaded sub-issues, a parent before its children.
function fit(issues, query, notes) {
  const kept = new Set();
  let used = 0;
  const add = (issue) => {
    const size = printedSize(row(issue, query, {}));
    if (used + size > TREE_BUDGET) return false;
    used += size;
    kept.add(issue.id);
    return true;
  };
  const listed = issues.filter((issue) => !issue.isLoaded);
  const count = listed.findIndex((issue) => !add(issue));
  if (count >= 0) notes.push(`Only the first ${count} of ${listed.length} issues fit, because of the length of this panel's prompts.`);
  const { children, roots } = nest(issues, query);
  let left = 0;
  const visit = (issue) => {
    if (issue.isLoaded && !(kept.has(issue.parent) && add(issue))) left += 1;
    (children.get(issue.id) || []).forEach(visit);
  };
  roots.forEach(visit);
  if (left) notes.push(`${left} sub-issues are left out, because of the length of this panel's prompts.`);
  return { issues: issues.filter((issue) => kept.has(issue.id)), used };
}

// The rows of `issues` (roots of `nesting`) with their sub-issues. Folded, but for a filter's: those are open, so what
// matches is seen. Issues deeper than a list nests stay at its last level.
function rows(issues, nesting, query, details, depth = 1) {
  return issues.flatMap((issue) => {
    const result = row(issue, query, details);
    if (query.hierarchy && issue.parent && !nesting.ids.has(issue.parent)) {
      const sameRepo = issue.parent.startsWith(`${issue.repo}#`);
      result.subtitle += ` · in ${sameRepo ? issue.parent.slice(issue.repo.length) : issue.parent}`;
    }
    const below = nesting.children.get(issue.id);
    if (!below) return [result];
    if (depth === MAX_DEPTH) return [result, ...rows(below, nesting, query, details, depth)];
    result.children = rows(below, nesting, query, details, depth + 1);
    result.collapsed = !(query.text || query.label || query.hasSession);
    return [result];
  });
}

// MARK: - Query

// The toolbar values in force. "This Repo" needs the session's repository on github.com: gh reaches another host only
// once signed in there, and an SSH alias isn't a host. `source` is a scope, `view:<id>`, or `projects` (no view chosen).
function readQuery(input) {
  const state = object(input.state);
  const repo = githubRepo(object(input.context).repo);
  const source = typeof state.source === "string" ? state.source : sourceBefore(state);
  const view = source.startsWith("view:") && source.length > 5 ? source.slice(5) : null;
  let scope = view || source === "projects" ? "project" : SCOPES.some((s) => s.value === source && s.flag) ? source : "assigned";
  if (scope === "repo" && !repo) scope = "assigned";
  const isProject = scope === "project"; // its view decides the state and the order
  const sorts = isProject ? [] : sortsFor(scope);
  return {
    scope,
    repo,
    sort: sorts.some((s) => s.value === state.sort) ? state.sort : "updated",
    state: isProject ? "all" : STATES.some((s) => s.value === state.state) ? state.state : "open",
    view,
    known: knownViews(),
    label: typeof state.label === "string" && state.label !== "" ? state.label : null,
    text: typeof state.query === "string" && state.query.trim() !== "" ? state.query : null,
    hasSession: state.hasSession === true,
    // GitHub doesn't tell whether a view has its own Show hierarchy on.
    hierarchy: canNest(scope) && state.hierarchy !== false,
    sessions: sessionsByIssue(object(input.context).workItems),
    props: object(input.props),
  };
}

// The source of a tab last used when a scope and a project view were two controls.
function sourceBefore(state) {
  if (state.scope !== "project") return `${state.scope}`;
  return typeof state.view === "string" && state.view !== "" ? `view:${state.view}` : "projects";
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
  const asked = query.scope === "project" ? ["project", query.view || `of ${query.repo || ""}`] : issuesArguments(query);
  return [...asked, ...(query.hierarchy ? ["hierarchy"] : [])].join("\u001f");
}

// The cached list to show: its own, else the same one loaded with the other hierarchy setting. A flat list takes the newest
// of the two.
function cachedList(lists, query) {
  const own = lists.entries[listKey(query)];
  if (query.hierarchy) return own || lists.entries[listKey({ ...query, hierarchy: false })];
  const whole = canNest(query.scope) ? lists.entries[listKey({ ...query, hierarchy: true })] : undefined;
  return own && !(whole && whole.at > own.at) ? own : whole;
}

// Only these lists say an issue's parent.
function canNest(scope) {
  return scope === "project" || scope === "repo";
}

function issuesArguments(query) {
  if (query.scope === "repo") {
    // `gh issue list` knows parents only in recent versions, and an older one would fail the whole list.
    const [owner, name] = query.repo.split("/");
    const states = query.state === "all" ? "" : `, states: [${query.state.toUpperCase()}]`;
    return graphqlCommand({ owner, name, ...(query.label ? { label: query.label } : {}) }, `query($owner: String!, $name: String!${query.label ? ", $label: String!" : ""}) {
  repository(owner: $owner, name: $name) {
    issues(first: ${LIMIT}, orderBy: {field: CREATED_AT, direction: DESC}${states}${query.label ? ", labels: [$label]" : ""}) { nodes { ${ISSUE_FIELDS} ${HIERARCHY_FIELDS} } }
  }
}`).slice(1);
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

// The calls for one issue's detail, run at once: the issue, its comments, and its status and issue fields. Those two are in
// GitHub's public preview: in a call of their own, a change to them never costs the rest.
function detailCommands(ref) {
  const [owner, name] = ref.repo.split("/");
  const ask = (selection) => graphqlCommand({ owner, name }, `query($owner: String!, $name: String!) {
  repository(owner: $owner, name: $name) { issue(number: ${ref.number}) { ${selection} } }
}`);
  const field = "field { ... on IssueFieldCommon { name } }";
  return [
    ["gh", "issue", "view", `${ref.number}`, "-R", `${HOST}/${ref.repo}`, "--json", VIEW_FIELDS],
    ask(`comments(last: ${MAX_COMMENTS}) { totalCount nodes { id author { login } createdAt body isMinimized minimizedReason } }`),
    ask(`status { name } issueFieldValues(first: 50) { nodes {
      ... on IssueFieldSingleSelectValue { option: value ${field} }
      ... on IssueFieldMultiSelectValue { options { name } ${field} }
      ... on IssueFieldNumberValue { number: value ${field} }
      ... on IssueFieldDateValue { date: value ${field} }
      ... on IssueFieldTextValue { text: value ${field} }
    } }`),
  ];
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

// MARK: - Pictures

// How Percolator fetches a picture an issue shows: GitHub gives a private repository's attachments only to a signed-in
// person, so those, and nothing else, are asked for with gh's login. Without one the address is tried as written.
function imageAnswer(url) {
  if (typeof url !== "string" || !url.startsWith(ATTACHMENTS)) return { panelAPI: 1, image: null };
  const token = percolator.run(["gh", "auth", "token", "--hostname", HOST]);
  const login = token.status === 0 ? token.stdout.trim() : "";
  return { panelAPI: 1, image: login ? { headers: { Authorization: `token ${login}` } } : null };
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

// A JSON list of issues as `gh search issues` prints it, or `plainIssue`; null when it isn't one.
function parseIssues(text) {
  const entries = parse(text);
  if (!Array.isArray(entries)) return null;
  return entries.flatMap((entry) => {
    const e = object(entry);
    const name = object(e.repository).nameWithOwner;
    const parent = object(e.parent);
    const above = object(parent.repository).nameWithOwner;
    const { total, completed } = object(e.subIssuesSummary);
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
      ...(typeof above === "string" && Number.isInteger(parent.number) ? { parent: `${above}#${parent.number}` } : {}),
      ...(total > 0 ? { subIssues: { total, completed: Number.isInteger(completed) ? completed : 0 } } : {}),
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
//
// GitHub takes seconds for 100 items, longer the more is asked of each, so an item's issue and its field values are two
// calls at once, both ends of the list are read at once, and only what the view sorts, groups or shows is asked for.

// The person's views; with `repo` also the projects linked to the session's repository (one of them is the best first
// view), with `view` how that one sorts and groups (asking it of every view costs far more of GitHub's rate limit).
function viewsCommand(repo, view) {
  const [owner, name] = (repo || "").split("/");
  const types = [...(repo ? ["$owner: String!", "$name: String!"] : []), ...(view ? ["$view: ID!"] : [])];
  return graphqlCommand({ ...(repo ? { owner, name } : {}), ...(view ? { view } : {}) }, `query${types.length ? `(${types.join(", ")})` : ""} {
  ${repo ? "repository(owner: $owner, name: $name) { projectsV2(first: 20) { nodes { id } } }" : ""}
  viewer { projectsV2(first: 100, query: "is:open", orderBy: {field: NUMBER, direction: DESC}) { nodes {
    id title closed views(first: 50) { nodes { id name filter } }
  } } }
  ${view ? CONFIG : ""}
}${view ? CONFIG_FRAGMENT : ""}`);
}

function configCommand(view) {
  return graphqlCommand({ view }, `query($view: ID!) { ${CONFIG} }${CONFIG_FRAGMENT}`);
}

const CONFIG = `view: node(id: $view) { ... on ProjectV2View {
    sortByFields(first: 10) { nodes { direction field { ...Config } } }
    groupByFields(first: 1) { nodes { ...Config } }
    verticalGroupByFields(first: 1) { nodes { ...Config } }
    fields(first: 50) { nodes { ...Config } }
  } }`;
const CONFIG_FRAGMENT = `
fragment Config on ProjectV2FieldConfiguration {
  ... on ProjectV2FieldCommon { id name dataType } ... on ProjectV2SingleSelectField { options { id name } }
}`;

// What a field reads from the issue beyond what every row needs.
const CONTENT_FIELDS = {
  ASSIGNEES: "assignees(first: 10) { nodes { login } }",
  ISSUE_TYPE: "issueType { name }",
  MILESTONE: "milestone { title }",
  PARENT_ISSUE: "parent { title }",
};
// The fields whose values are the item's, not its issue's.
const VALUE_FIELDS = ["SINGLE_SELECT", "ITERATION", "NUMBER", "DATE", "TEXT"];

// What a view's issues are asked for: `content` of the issue, `values` of the item, null when the view uses none.
function viewSelections(view) {
  const { sortByFields, groupByFields, verticalGroupByFields, fields } = view.config;
  const ordering = [...nodes(sortByFields).map((s) => object(s.field)), ...nodes(groupByFields), ...nodes(verticalGroupByFields)];
  const types = new Set(ordering.map((f) => f.dataType));
  const extra = Object.keys(CONTENT_FIELDS).filter((type) => types.has(type)).map((type) => CONTENT_FIELDS[type]);
  const content = `__typename ... on Issue { ${ISSUE_FIELDS} ${view.hierarchy ? HIERARCHY_FIELDS : ""} ${extra.join(" ")} }`;
  if (!VALUE_FIELDS.some((type) => types.has(type)) && !nodes(fields).some((f) => f.dataType === "SINGLE_SELECT")) return { content, values: null };
  // A field such as Priority is the project's own or an issue field (ProjectV2ItemIssueFieldValue): both are asked for.
  // Only an issue field's values know its options, which order it.
  const options = ordering.some((f) => f.dataType === "SINGLE_SELECT" && !(Array.isArray(f.options) && f.options.length));
  const values = `fieldValues(first: 50) { nodes {
        ... on ProjectV2ItemFieldSingleSelectValue { field { ...FieldID } option: name color optionId }
        ... on ProjectV2ItemFieldIterationValue { field { ...FieldID } title startDate }
        ... on ProjectV2ItemFieldNumberValue { field { ...FieldID } number }
        ... on ProjectV2ItemFieldDateValue { field { ...FieldID } date }
        ... on ProjectV2ItemFieldTextValue { field { ...FieldID } text }
        ... on ProjectV2ItemIssueFieldValue { field { ...FieldID } issueFieldValue {
          ... on IssueFieldSingleSelectValue { option: value color optionId ${options ? "field { ... on IssueFieldSingleSelect { options { id name } } }" : ""} }
          ... on IssueFieldNumberValue { number: value }
          ... on IssueFieldDateValue { date: value }
          ... on IssueFieldTextValue { text: value }
        } }
      } }`;
  return { content, values };
}

const FIELD_ID = `
fragment FieldID on ProjectV2FieldConfiguration { ... on ProjectV2FieldCommon { id } }`;

// The calls for one page of a view's items: the issues, and the items' field values when the view uses any.
function pageCommands(view, end, after) {
  const { content, values } = viewSelections(view);
  const selections = [`content { ${content} }`, ...(values ? [values] : [])];
  return selections.map((selection) => graphqlCommand(
    { project: view.project, filter: view.filter, ...(after ? { after } : {}) },
    `query($project: ID!, $filter: String${after ? ", $after: String" : ""}) {
  project: node(id: $project) { ... on ProjectV2 { items(${end}: ${PAGE}, query: $filter${after ? ", after: $after" : ""}) {
    totalCount pageInfo { hasNextPage endCursor }
    nodes { id ${selection} }
  } } }
}${selection === values ? FIELD_ID : ""}`));
}

// Adds to `found` (an issue and its item, by the issue's id) the sub-issues the view doesn't list, at every level: closed,
// outside its filter, its project or its repository. Only issues that have more than are here are asked about, a level or
// more a round trip. What can't be loaded costs only itself: `{notes, lost}`, `lost` why some couldn't be.
function loadSubIssues(view, found) {
  const started = Date.now();
  const { content, values } = viewSelections(view);
  const notes = new Set();
  let lost;
  let room = MAX_SUB_ISSUES;
  let waiting = [...found.values()];
  for (;;) {
    const here = new Map();
    for (const { issue } of found.values()) here.set(issue.parent, (here.get(issue.parent) || 0) + 1);
    waiting = waiting.filter(({ issue, item }) => issue.subIssues && issue.subIssues.total > (here.get(issue.id) || 0) && typeof item.content.id === "string");
    if (!waiting.length) break;
    const seconds = SUB_ISSUES_SECONDS - (Date.now() - started) / 1000;
    if (room === 0 || seconds < 1) {
      if (room === 0) notes.add(TOO_MANY);
      else lost = "it took too long.";
      break;
    }
    // Calls run at once, each for about a page of sub-issues. What doesn't fit waits for the next round.
    const calls = [];
    const later = [];
    for (const entry of waiting) {
      const total = Math.min(entry.issue.subIssues.total, PAGE);
      const last = calls.at(-1);
      if (last && last.size + total <= PAGE) {
        last.parents.push({ ...entry, total });
        last.size += total;
      } else if (calls.length < SUB_ISSUES_CALLS) calls.push({ parents: [{ ...entry, total }], size: total });
      else later.push(entry);
    }
    const answers = percolator.runAll(calls.map(({ parents }) => ({ argv: subIssuesCommand(parents, content, values), timeout: seconds }))).map(graphqlAnswer);
    waiting = later;
    answers.forEach((answer, call) => {
      const data = object(answer.data);
      if (!Object.keys(data).length) lost = answer.failed || UNREADABLE;
      else if (answer.error) notes.add(`GitHub left out some sub-issues: ${answer.error}`);
      calls[call].parents.forEach(({ issue: parent }, n) => {
        for (const node of nodes(object(data[`p${n}`]).subIssues)) {
          const own = nodes(node.projectItems).find((i) => object(i.project).id === view.project);
          const item = { content: node, fieldValues: object(own).fieldValues };
          const issue = projectIssue(item);
          if (!issue || found.has(issue.id)) continue;
          if (room === 0) {
            notes.add(TOO_MANY);
            return;
          }
          room -= 1;
          const entry = { issue: { ...issue, parent: parent.id, isLoaded: true }, item };
          found.set(issue.id, entry);
          waiting.push(entry);
        }
      });
    });
  }
  if (lost) notes.add(`Couldn't load some sub-issues: ${lost}`);
  return { notes: [...notes], lost };
}

function subIssuesCommand(parents, content, values) {
  const asks = parents.map(({ total }, n) => `p${n}: node(id: $p${n}) { ... on Issue { subIssues(first: ${total}) { nodes { ${content}
    ${values ? `projectItems(first: 10) { nodes { project { id } ${values} } }` : ""} } } } }`);
  return graphqlCommand(Object.fromEntries(parents.map(({ item }, n) => [`p${n}`, item.content.id])),
    `query(${parents.map((_, n) => `$p${n}: ID!`).join(", ")}) {
  ${asks.join("\n  ")}
}${values ? FIELD_ID : ""}`);
}

const TOO_MANY = `Only ${MAX_SUB_ISSUES} sub-issues beyond those this view lists are shown.`;

// The ends of a list to read at once: one when it is known to fit a page, or to be too long for its end to be shown.
function endsToRead(total) {
  return Number.isInteger(total) && (total <= PAGE || total > PAGE * PROJECT_PAGES) ? ["first"] : ["first", "last"];
}

// GitHub's option colours, by name.
const OPTION_TINTS = {
  GRAY: "#59636E", BLUE: "#0969DA", GREEN: "#1A7F37", YELLOW: "#9A6700", ORANGE: "#BC4C00", RED: "#CF222E", PINK: "#BF3989", PURPLE: "#8250DF",
};

// The issues of the chosen view (until one is chosen, `defaultView`), as `loadIssues` answers, plus `project`: `{title,
// view, notes, more, plan}`. The cached entry holds the finished list: already sorted, each issue with its group and fields.
// Its `plan` (the view as it was, and how many items it had) lets the next run ask for the items without waiting for the
// views; a view changed since is asked for again.
//
// A refresh that couldn't load the sub-issues fails when the list it would replace has them all.
function loadProject(query, asked, listed, previous, isRefresh) {
  const kept = listed ? object(listed.project) : {};
  let project = Array.isArray(kept.issues) && typeof kept.view === "string" && Array.isArray(kept.notes) ? kept : null;
  const fetched = !project;
  if (!project) {
    const plan = readPlan(object(object(previous).project).plan, query.view);
    const guess = query.view || (plan ? plan.id : null);
    const early = plan ? endsToRead(plan.total).flatMap((end) => pageCommands({ ...plan, hierarchy: query.hierarchy }, end)) : [];
    const [viewsRun, ...earlyRuns] = percolator.runAll([viewsCommand(query.repo, guess), ...early]);
    const viewsResult = graphqlAnswer(viewsRun);
    const found = learnViews(query, viewsResult);
    if (!found) return failed(viewsResult, toolbar(query, []));
    if (!found.length) return { tree: tree(toolbar(query, []), null, empty("tray", "No Projects", "You have no open GitHub projects of your own.")) };
    const view = query.view ? found.find((v) => v.id === query.view) : defaultView(found, object(viewsResult.data.repository).projectsV2, (query.repo || "").split("/")[1]);
    if (!view) {
      return { tree: tree(toolbar(query, []), null, empty("questionmark.folder", "View Not Found",
        "The view you chose was deleted, or its project was closed or deleted. Choose another view.")) };
    }
    const bar = toolbar(query, [], { view: view.id });
    let config = view.id === guess ? viewsResult.data.view : null;
    if (!config) {
      const configResult = graphqlAnswer(percolator.run(configCommand(view.id)));
      config = object(configResult.data).view;
      if (!config) return failed(configResult, bar);
    }
    const now = { id: view.id, project: view.project, filter: view.filter, config, hierarchy: query.hierarchy };
    const isSame = plan && [plan.id, plan.project, plan.filter, JSON.stringify(plan.config)].join() === [now.id, now.project, now.filter, JSON.stringify(config)].join();
    const made = fetchView(now, isSame ? endsToRead(plan.total) : ["first", "last"], isSame ? earlyRuns : null);
    if (!made.issues) return failed(made, bar);
    const old = object(previous);
    if (made.lost && isRefresh && old.hierarchy === true && !object(old.project).lost) return failed({ failed: made.lost }, bar);
    project = { view: view.id, title: view.title, ...made };
  }
  const detailRuns = asked ? percolator.runAll(detailCommands(asked)) : null;
  return { issues: project.issues, labels: project.issues.flatMap((i) => i.labels), detailRuns, project, entry: fetched ? { project, hierarchy: query.hierarchy } : null };
}

// The views of the open projects in `viewsCommand`'s answer, null when it has none to read; `query.known` and the cache
// follow it. A call that failed for a passing reason leaves both as they were.
function learnViews(query, answer) {
  const projects = object(object(object(answer.data).viewer).projectsV2).nodes;
  const found = !Array.isArray(projects) ? null : projects.map(object).filter((p) => p.closed !== true)
    .flatMap((p) => nodes(p.views).map((v) => ({
      id: v.id, name: `${v.name}`, project: p.id, projectTitle: `${p.title}`, title: `${p.title} › ${v.name}`, filter: v.filter || "",
    })));
  if (found || answer.noPermission) {
    query.known = { views: found ? found.map(({ id, name, projectTitle }) => ({ id, name, projectTitle })) : null };
    percolator.cache.write(VIEWS_FILE, JSON.stringify(query.known));
  }
  return found;
}

// `{views}` as last learnt; null views: never fetched, or not allowed.
function knownViews() {
  const { views } = object(parse(percolator.cache.read(VIEWS_FILE)));
  if (!Array.isArray(views)) return { views: null };
  return { views: views.map(object).filter((v) => [v.id, v.name, v.projectTitle].every((t) => typeof t === "string")) };
}

// A cached plan, when it is one and of the chosen view (any, until one is chosen).
function readPlan(value, chosen) {
  const plan = object(value);
  const isPlan = [plan.id, plan.project, plan.filter].every((v) => typeof v === "string") && plan.config === object(plan.config);
  return isPlan && (!chosen || plan.id === chosen) ? plan : null;
}

// The first view of the session's own project: one linked to its repository, else one named after it, else GitHub's first.
function defaultView(views, linked, repoName) {
  const ids = nodes(linked).map((p) => p.id);
  return views.find((v) => ids.includes(v.project))
    || views.find((v) => repoName && v.projectTitle.toLowerCase() === repoName.toLowerCase())
    || views[0];
}

const NOT_A_VIEW = { failed: "gh printed something that isn't a project view." };

// `{issues, notes, more, plan}` of a view, or a failed `gh` result: a page that fails fails the list, never shortens it.
// `runs` are the finished `pageCommands` of `ends`, when they were already run.
function fetchView(view, ends, runs) {
  const { config } = view;
  const results = runs || percolator.runAll(ends.flatMap((end) => pageCommands(view, end)));
  const size = results.length / ends.length;
  let changed = false;
  // One page: read once more when the list moved between its calls.
  const read = (answers, end, after) => {
    const page = readPage(answers);
    if (page.failure || !page.isTorn) return page;
    const again = readPage(percolator.runAll(pageCommands(view, end, after)));
    changed = changed || again.isTorn === true;
    return again;
  };
  const pages = [read(results.slice(0, size), "first")];
  for (;;) {
    let page = pages.at(-1);
    if (page.failure) return page.failure;
    if (!page.next || pages.length === PROJECT_PAGES) break;
    if (ends.length > 1 && page.total <= (pages.length + 1) * PAGE) {
      // The list's end, read with its start, joins on; a list that grew or shrank meanwhile is read on from here instead.
      const end = read(results.slice(size), "last");
      if (end.failure) return end.failure;
      if (end.total === page.total) {
        pages.push({ ...end, next: null });
        break;
      }
    }
    page = read(percolator.runAll(pageCommands(view, "first", page.next)), "first", page.next);
    pages.push(page);
  }
  const items = pages.flatMap((page) => page.items);
  const { total } = pages.at(-1);
  const more = pages.at(-1).next !== null;
  const withheld = pages.map((page) => page.withheld).find(Boolean);

  const notes = more ? [`Only the first ${items.length} of this view's ${total} items were searched.`] : [];
  if (changed) notes.push("This view changed while it was read: some issues may miss a field until the next refresh.");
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
  const { notes: missing, lost } = view.hierarchy ? loadSubIssues(view, byID) : { notes: [] };
  notes.push(...missing);
  const entries = [...byID.values()].map(({ issue, item }) => {
    const value = group && fieldValue(group, item);
    const fields = badgeFields.map((f) => ({ ...fieldValue(f, item), name: f.name })).filter((v) => v.text)
      .map((v) => (OPTION_TINTS[v.color] ? { name: v.name, text: v.text, tint: OPTION_TINTS[v.color] } : { name: v.name, text: v.text }));
    return {
      issue: { ...issue, fields, ...(group ? { group: value ? value.text : null } : {}) },
      groupKey: value ? (value.day || value.key) : null,
      keys: sorts.map((s) => (fieldValue(s.field, item) || { key: null }).key),
    };
  });
  const groupSort = group && sorts.find((s) => s.field.id === group.id);
  entries.sort((a, b) => {
    for (let n = 0; n < sorts.length; n += 1) {
      const order = compareKeys(a.keys[n], b.keys[n], sorts[n].descending);
      if (order) return order;
    }
    return 0; // the board's order: sorting is stable
  });
  // Sub-issues follow this order under a parent, whatever their own group.
  entries.forEach((entry, n) => (entry.issue.order = n));
  if (group) entries.sort((a, b) => compareKeys(a.groupKey, b.groupKey, Boolean(groupSort && groupSort.descending)));
  return { issues: entries.map((e) => e.issue), groupName: group ? group.name : null, notes, more, lost, plan: { ...view, total } };
}

// One page from the answers to its `pageCommands`: `{items, total, next, withheld}`, or `{failure}` when either failed.
// `next` is the cursor of the page after it; `isTorn`: the two calls didn't answer for the same items.
function readPage(runs) {
  const answers = runs.map(graphqlAnswer);
  const connections = answers.map((answer) => object(object(object(answer.data).project).items));
  const bad = connections.findIndex((connection) => !Array.isArray(connection.nodes));
  if (bad >= 0) return { failure: answers[bad] };
  const [issues, values] = connections;
  const valuesByItem = new Map(nodes(values).map((node) => [node.id, node.fieldValues]));
  const { hasNextPage, endCursor } = object(issues.pageInfo);
  return {
    items: issues.nodes.map(object).map((node) => ({ content: node.content, fieldValues: valuesByItem.get(node.id) })),
    total: issues.totalCount,
    next: hasNextPage === true && typeof endCursor === "string" ? endCursor : null,
    isTorn: connections.length > 1 && issues.nodes.some((node) => object(node).id && !valuesByItem.has(node.id)),
    withheld: answers.map((answer) => answer.error).find(Boolean),
  };
}

// Variables go as raw strings (`-f`), so a filter starting with `@` is never read as a file.
function graphqlCommand(variables, query) {
  const fields = Object.entries({ ...variables, query }).flatMap(([name, value]) => ["-f", `${name}=${value}`]);
  return ["gh", "api", "graphql", "--hostname", HOST, ...fields];
}

// The answer to a GraphQL call: how it failed as `gh` says it (`{noPermission}` included), with the answer's `data` when there is any.
// gh also fails when GitHub answers in part, such as for an item whose organization wants another sign-in: then `data`
// and `error`.
function graphqlAnswer(result) {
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
  return parseIssues(JSON.stringify([plainIssue(content)]))[0] || null;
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

// One section per value of the field the view is grouped by, else one without a header (the source menu names the view).
// A sub-issue is in its parent's.
function projectList(issues, query, details, project) {
  const nesting = nest(issues, query);
  if (!project.groupName) {
    return { kind: "list", selection: "single", sections: [{ id: "issues", rows: rows(nesting.roots, nesting, query, details) }] };
  }
  const groups = new Map();
  for (const issue of nesting.roots) {
    const title = issue.group == null ? `No ${project.groupName}` : issue.group;
    const id = issue.group == null ? "none" : `group:${title}`;
    if (!groups.has(id)) groups.set(id, { id, title, rows: [] });
    groups.get(id).rows.push(...rows([issue], nesting, query, details));
  }
  return { kind: "list", selection: "single", sections: [...groups.values()] };
}

// What the panel lists: the scopes, then every project's views. A chosen view that is gone stays, so the menu shows what
// was chosen. "GitHub Projects…" stands for views that aren't known, and leads to allowing them.
function sourcePicker(query, project) {
  const { views } = query.known;
  const view = project ? project.view : query.view;
  const value = query.scope !== "project" ? query.scope : view ? `view:${view}` : "projects";
  const options = SCOPES.filter((s) => s.flag && (s.value !== "repo" || query.repo)).map((s) => ({ value: s.value, title: s.title, section: "Issues" }));
  for (const v of views || []) {
    options.push({ value: `view:${v.id}`, title: `${v.projectTitle} › ${v.name}`, section: v.projectTitle, shortTitle: v.name });
  }
  if (value.startsWith("view:") && !options.some((o) => o.value === value)) {
    options.push({ value, title: views ? "Deleted View" : (project && project.title) || "Project View", section: "GitHub Projects" });
  }
  if (!views || value === "projects") options.push({ value: "projects", title: "GitHub Projects…", section: "GitHub Projects" });
  return { kind: "picker", id: "source", title: "Show", value, prominent: true, options };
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
  const isProject = query.scope === "project"; // its view decides the state and the order
  // The hierarchy and a sort hide nothing: without a default they never count as a filter.
  const filters = [
    ...(isProject ? [] : [{ kind: "picker", id: "state", title: "State", value: query.state, default: "open", options: STATES }]),
    { kind: "picker", id: "label", title: "Label", value: query.label || "", default: "",
      options: [{ value: "", title: "All Labels" }, ...names.map((n) => ({ value: n, title: n }))] },
    { kind: "toggle", id: "hasSession", title: "With Session", symbol: "bubble.left.and.bubble.right", value: query.hasSession, default: false },
    ...(canNest(query.scope) ? [{ kind: "toggle", id: "hierarchy", title: "Show Hierarchy", symbol: "list.bullet.indent", value: query.hierarchy }] : []),
    ...(isProject ? [] : [{ kind: "picker", id: "sort", title: "Sort By", value: query.sort,
      options: sortsFor(query.scope).map((s) => ({ value: s.value, title: s.title })) }]),
  ];
  return [
    sourcePicker(query, project),
    { kind: "spacer" },
    { kind: "menu", id: "filters", title: "Filter", symbol: "line.3.horizontal.decrease.circle", items: filters },
    { kind: "search", id: "query", placeholder: "Filter", ...(query.text ? { value: query.text } : {}) },
  ];
}

function emptyMessage(query) {
  if (query.label || query.hasSession) return "No issues match these filters. Clear them in the Filter menu.";
  if (query.text) return "No issues match this text.";
  const state = query.state === "all" ? "" : `${query.state} `;
  return SCOPES.find((s) => s.value === query.scope).empty.replace("{state}", state);
}

// One section per repository, placed where its first issue falls in the chosen sort; "This Repo" is one section named after it.
function list(issues, query, details) {
  const sections = [];
  if (query.scope === "repo") {
    const nesting = nest(issues, query);
    sections.push({ id: "issues", title: query.repo, rows: rows(nesting.roots, nesting, query, details) });
  } else {
    const byRepo = new Map();
    for (const issue of issues) {
      if (!byRepo.has(issue.repo)) byRepo.set(issue.repo, []);
      byRepo.get(issue.repo).push(issue);
    }
    for (const [repo, found] of byRepo) sections.push({ id: repo, title: repo, rows: found.map((i) => row(i, query, details)) });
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
  const fields = (issue.fields || []).map(({ name, ...badge }) => badge);
  const badges = [...fields, ...labels].slice(0, MAX_BADGES);
  if (sessionOn(issue, query)) badges.unshift({ text: "Session", role: "info" });
  if (badges.length) result.badges = badges;
  const accessories = [];
  if (query.hierarchy && issue.subIssues) accessories.push({ kind: "text", value: `${issue.subIssues.completed} of ${issue.subIssues.total}` });
  // The date the list is sorted by: created under Created, else updated.
  const date = query.sort === "created" ? issue.createdAt : issue.updatedAt;
  if (date) accessories.push({ kind: "date", value: date });
  if (issue.comments > 0) accessories.push({ kind: "count", value: issue.comments, symbol: "bubble.left" });
  if (accessories.length) result.accessories = accessories;
  const shown = details[issue.id];
  if (shown) result.detail = shown.kind === "detail" ? shownDetail(shown, issue, query) : shown;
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
        verb: "session.create", remote: `https://${HOST}/${issue.repo}`, prompt: fill(prompt, issue), issue: issue.url,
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

// A detail as this tab shows it. It is cached without its buttons, which carry this tab's props, never the tab's that
// fetched it, and without the project view's fields, which another scope doesn't show.
function shownDetail(kept, issue, query) {
  const [state, ...rest] = kept.fields;
  const names = new Set(rest.map((f) => f.label.toLowerCase()));
  // An issue field the view shows is already there. A list an earlier version cached doesn't name its fields.
  const own = (issue.fields || []).filter((f) => f.name && !names.has(f.name.toLowerCase())).map((f) => ({ label: f.name, value: f.text }));
  return { ...kept, fields: [state, ...own, ...rest], actions: actions(issue, query) };
}

// The detail from the answers to `detailCommands`: `{node, isWhole}`; not whole when the issue, its comments or its fields
// didn't load.
function detail([viewRun, commentsRun, fieldsRun], issue) {
  const result = gh(viewRun);
  const view = result.output != null ? parse(result.output) : null;
  if (!view || typeof view !== "object" || Array.isArray(view)) {
    return { node: error("Couldn't Load the Issue", result.failed || "gh couldn't show this issue."), isWhole: false };
  }
  const extras = askedIssue(fieldsRun);
  const thread = askedIssue(commentsRun);
  const hasThread = Array.isArray(object(thread.issue.comments).nodes);
  const isOpen = String(view.state).toLowerCase() !== "closed";
  const status = words(object(extras.issue.status).name);
  const fields = [{ label: "State", value: status ? status.text : isOpen ? "Open" : "Closed", role: isOpen ? "success" : "merged" }];
  fields.push(...nodes(extras.issue.issueFieldValues).map(issueField).filter(Boolean));
  if (typeof object(view.author).login === "string") fields.push({ label: "Author", value: view.author.login });
  const assignees = (Array.isArray(view.assignees) ? view.assignees : []).map((a) => object(a).login).filter((l) => typeof l === "string");
  fields.push({ label: "Assignees", value: assignees.length ? assignees.join(", ") : "None" });
  const milestone = object(view.milestone).title;
  if (typeof milestone === "string" && milestone !== "") fields.push({ label: "Milestone", value: milestone });
  if (typeof view.createdAt === "string") fields.push({ label: "Created", value: view.createdAt, format: "date" });
  if (typeof view.updatedAt === "string") fields.push({ label: "Updated", value: view.updatedAt, format: "date" });
  const body = cut((typeof view.body === "string" ? view.body : "").trim(), MAX_BODY).text || "No description.";
  const comments = hasThread ? commentsSection(thread.issue.comments, MAX_THREAD - printedSize(body))
    : { ...COMMENTS, note: `Couldn't load the comments: ${thread.failed || UNREADABLE}`, entries: [] };
  return {
    node: {
      kind: "detail",
      title: typeof view.title === "string" ? view.title : issue.title,
      subtitle: issue.id,
      fields,
      text: body,
      markdown: true,
      ...(comments ? { sections: [comments] } : {}),
    },
    isWhole: hasThread && !thread.failed && !extras.failed,
  };
}

const UNREADABLE = "gh couldn't read this issue.";

// The issue a GraphQL call of `detailCommands` answered with: `{issue, failed}`, both when GitHub answered in part.
function askedIssue(run) {
  const answer = graphqlAnswer(run);
  const issue = object(object(answer.data).repository).issue;
  const failed = answer.error || (issue ? null : (run.status !== 0 && answer.failed) || UNREADABLE);
  return { issue: object(issue), failed };
}

// An issue field's value as a field of the detail, whatever its type; null when empty.
function issueField(value) {
  const label = object(value.field).name;
  const options = Array.isArray(value.options) ? value.options.map((o) => object(o).name).join(", ") : null;
  const shown = [value.option, options, value.number, value.date, value.text].find((v) => v != null && v !== "");
  return typeof label === "string" && shown !== undefined ? { label, value: `${shown}` } : null;
}

const COMMENTS = { id: "comments", title: "Comments" };

// An issue's comments as a section of its detail, oldest first: the latest that fit `room` bytes, with a note saying how
// many earlier ones are left out. Null without comments.
function commentsSection(connection, room) {
  const latest = nodes(connection);
  const entries = [];
  for (const comment of latest.reverse()) {
    const entry = { id: `${comment.id}`, title: object(comment.author).login || "ghost" }; // ghost: GitHub's name for a deleted account
    if (typeof comment.createdAt === "string") entry.date = comment.createdAt;
    if (comment.isMinimized === true) {
      // Hidden on GitHub, as spam or off-topic: it says so, never what it holds.
      const reason = words(comment.minimizedReason);
      entry.badges = [{ text: reason ? `Hidden as ${reason.text.toLowerCase().replace(/_/g, "-")}` : "Hidden", role: "neutral" }];
    } else {
      const { text, isCut } = cut((typeof comment.body === "string" ? comment.body : "").trim(), MAX_COMMENT);
      Object.assign(entry, { text, markdown: true });
      if (isCut) entry.badges = [{ text: "Shortened", role: "neutral" }];
    }
    room -= printedSize(entry);
    if (room < 0) break;
    entries.unshift(entry);
  }
  const total = object(connection).totalCount;
  const missing = Math.max(Number.isInteger(total) ? total : 0, latest.length) - entries.length;
  if (missing <= 0 && !entries.length) return null;
  if (missing <= 0) return { ...COMMENTS, entries };
  return { ...COMMENTS, note: missing === 1 ? "1 earlier comment isn't shown." : `${missing} earlier comments aren't shown.`, entries };
}

function cut(text, length) {
  const characters = Array.from(text);
  return characters.length > length ? { text: `${characters.slice(0, length).join("")}…`, isCut: true } : { text, isCut: false };
}

// Bytes of a value in the printed tree.
function printedSize(value) {
  return utf8Length(JSON.stringify(value));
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
