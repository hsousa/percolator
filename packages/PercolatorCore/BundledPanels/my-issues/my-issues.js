// My issues: GitHub issues assigned to you, created by you or mentioning you across GitHub, or the session's own
// repository's, read with the gh command. Rows open the issue, start a session on it or show the one it has, ask the session's agent about it
// or insert a reference; selecting a row loads the issue's body.
//
// Runs on Percolator's script runner (`percolator-panels`): `render(input)` gets the panel's stdin and returns the view
// tree. Customize copies this folder; edit it freely.
"use strict";

const LIMIT = 100; // issues per run (gh's --limit)
const MAX_BADGES = 6;
const MAX_BODY = 20000; // characters of an issue's body shown
const MAX_MESSAGE = 300; // characters of a gh error shown
const MAX_CACHED_DETAILS = 50;
const DETAIL_BUDGET = 256 * 1024; // bytes of cached details one tree carries beyond the selected row's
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

const SCOPES = [
  { value: "assigned", title: "Assigned", flag: "--assignee", empty: "No {state}issues are assigned to you." },
  { value: "created", title: "Created", flag: "--author", empty: "You have no {state}issues." },
  { value: "mentioned", title: "Mentioned", flag: "--mentions", empty: "No {state}issues mention you." },
  { value: "repo", title: "This Repo", flag: "--assignee", empty: "This repository has no {state}issues." },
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
  const key = issuesArguments(query).join("\u001f");
  const cached = lists.entries[key];
  const fresh = cached && typeof cached.at === "number" && Date.now() - cached.at < LIST_FRESH_MS;
  // Only the filter text changed (the last run asked for the same list): it is filtered here, never fetched, however old.
  const sameList = percolator.cache.read(LAST_FILE) === key;
  // Only which issues have a session changed: the list is drawn again, however old.
  const onlySessions = event.kind === "refresh" && Array.isArray(event.on) && event.on.length === 1 && event.on[0] === "workItems";
  const listed = asked || onlySessions || (event.kind === "state" && (fresh || sameList)) ? cached : undefined;
  percolator.cache.write(LAST_FILE, key);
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
  const parsed = issuesResult.output != null ? parseIssues(issuesResult.output, query.scope === "repo" ? query.repo : null) : null;
  // A list that couldn't be fetched again is never reused by a later selection.
  if (!listed && !parsed && lists.entries[key]) {
    delete lists.entries[key];
    saveCache(LISTS_FILE, "lists", lists, MAX_CACHED_LISTS);
  }

  if (issuesResult.missing) {
    return tree(null, null, empty("exclamationmark.triangle", "GitHub CLI Not Found",
      "My issues reads GitHub with the gh command. Install it, then sign in with gh auth login.",
      button("Get GitHub CLI", "safari", { verb: "open.url", url: INSTALL_URL })));
  }
  if (issuesResult.signedOut) {
    return tree(null, null, empty("person.crop.circle.badge.questionmark", "Sign In to GitHub",
      "The gh command isn't signed in. Sign in, then refresh this tab.",
      button("Sign In", "terminal", { verb: "terminal.run", command: "gh auth login", terminal: "GitHub Sign-In" })));
  }
  if (issuesResult.failed) return tree(toolbar(query, []), null, error("Couldn't Load Issues", issuesResult.failed));
  if (!parsed) return tree(toolbar(query, []), null, error("Couldn't Load Issues", "gh printed something that isn't a list of issues."));
  const sort = SORTS.find((s) => s.value === query.sort);
  const issues = parsed.sort((a, b) => compare(sort.key(b), sort.key(a)) || compare(b.updatedAt || "", a.updatedAt || "") || compare(a.id, b.id));
  if (!listed) {
    store(lists, key, { issues: issuesResult.output, labels: labelsResult && labelsResult.output != null ? labelsResult.output : null, at: Date.now() });
    saveCache(LISTS_FILE, "lists", lists, MAX_CACHED_LISTS);
  }

  let labels = labelsResult && labelsResult.output != null ? parseLabels(labelsResult.output) : null;
  if (!labels) labels = issues.flatMap((issue) => issue.labels);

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
  const matching = issues.filter((issue) => matches(issue, query.text) && (!query.hasSession || sessionOn(issue, query)));
  let budget = DETAIL_BUDGET;
  for (const issue of matching) {
    const entry = details.entries[issue.id];
    if (shown[issue.id] || !entry || entry.updatedAt !== (issue.updatedAt || "") || !entry.detail) continue;
    const size = utf8Length(JSON.stringify(entry.detail));
    if (size > budget) continue;
    budget -= size;
    shown[issue.id] = entry.detail;
  }

  const bar = toolbar(query, labels);
  // The tab's badge counts what was fetched, not what the filter shows. A full page may hide more.
  const count = issues.length >= LIMIT ? `${LIMIT}+` : `${issues.length}`;
  const badge = query.state === "open" && issues.length > 0 ? { text: count, role: "info" } : null;
  if (matching.length === 0) return tree(bar, badge, empty("checkmark.circle", "No Issues", emptyMessage(query)));
  return tree(bar, badge, list(matching, query, shown));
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
  const sorts = sortsFor(scope);
  return {
    scope,
    repo,
    sort: sorts.some((s) => s.value === state.sort) ? state.sort : "updated",
    state: STATES.some((s) => s.value === state.state) ? state.state : "open",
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

// MARK: - Tree

function tree(toolbar, badge, body) {
  const result = { panelAPI: 1, body };
  if (toolbar) result.toolbar = toolbar;
  if (badge) result.badge = badge;
  return result;
}

function toolbar(query, labels) {
  const names = [...new Set([...labels.map((l) => l.name), ...(query.label ? [query.label] : [])])]
    .sort((a, b) => a.localeCompare(b, undefined, { numeric: true, sensitivity: "base" }));
  return [
    { kind: "segmented", id: "scope", title: "Issues", value: query.scope,
      options: SCOPES.filter((s) => s.value !== "repo" || query.repo).map((s) => ({ value: s.value, title: s.title })) },
    { kind: "picker", id: "state", title: "State", value: query.state, options: STATES },
    { kind: "picker", id: "label", title: "Label", value: query.label || "",
      options: [{ value: "", title: "All Labels" }, ...names.map((n) => ({ value: n, title: n }))] },
    { kind: "picker", id: "sort", title: "Sort", value: query.sort,
      options: sortsFor(query.scope).map((s) => ({ value: s.value, title: s.title })) },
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
  const badges = issue.labels.slice(0, MAX_BADGES).map((l) => (tint(l.color) ? { text: l.name, tint: tint(l.color) } : { text: l.name }));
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
