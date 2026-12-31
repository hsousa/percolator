// Where Percolator's section goes on GitHub (ADR 0073, 0074): an issue's page and a project's side panel. One of these per
// site; section.js draws. Runs in an isolated world, unchanged in Percolator's browser and in the extensions.
// Only data-testid, roles and English labels: GitHub's class names are generated. Anything not found = null, never a guess.
(() => {
  const PANE = '[data-testid="issue-viewer-metadata-pane"]';
  const HEADER = '[data-testid="issue-header"]';
  const STICKY_HEADER = '[data-testid="issue-metadata-sticky"]';
  // A panel's sticky header wraps the issue's number when it holds one more button below this width.
  const STICKY_PANEL_MIN = 430;

  const key = (owner, repository, number) => `${owner}/${repository}#${number}`.toLowerCase();

  // The issue the address names, as WorkItem.key.
  const issue = () => {
    const page = /^\/([^/]+)\/([^/]+)\/issues\/(\d+)\/?$/.exec(location.pathname);
    if (page) return key(page[1], page[2], page[3]);
    if (!/^\/(orgs|users)\/[^/]+\/projects\/\d+(\/|$)/.test(location.pathname)) return null;
    const query = new URLSearchParams(location.search);
    const parts = query.get('pane') === 'issue' ? (query.get('issue') || '').split('|') : [];
    return parts.length === 3 && /^\d+$/.test(parts[2]) ? key(parts[0], parts[1], parts[2]) : null;
  };

  // The number in a title. Signed in, the title also holds the Edit button and its label, after the number.
  const number = (title) => {
    const controls = 'button, [role="tooltip"], [data-component="Tooltip"]';
    const own = [...title.querySelectorAll('*')].filter((e) => !e.closest(controls) && /^#\d+$/.test(e.textContent.trim()));
    if (own.length) return own[own.length - 1].textContent.trim().slice(1);
    const copy = title.cloneNode(true);
    for (const control of copy.querySelectorAll(controls)) control.remove();
    const end = /#(\d+)\s*$/.exec(copy.textContent);
    return end && end[1];
  };

  // The viewer on top and its sidebar; null until the title shows the address's issue (the address changes first).
  const viewer = () => {
    const named = issue();
    const panes = document.querySelectorAll(PANE);
    const pane = panes[panes.length - 1];
    if (!named || !pane) return null;
    let top = pane;
    while (top && !top.querySelector(`${HEADER} h1`)) top = top.parentElement;
    const shown = top && number(top.querySelector(`${HEADER} h1`));
    return shown && shown === named.split('#')[1] ? { top, pane } : null;
  };

  globalThis.percolatorSites = globalThis.percolatorSites || {};
  globalThis.percolatorSites.github = {
    issue,

    // GitHub rebuilds the sidebar until its app has the class `loaded`.
    ready() {
      const app = document.querySelector('react-app');
      return document.readyState === 'complete' && (!app || app.classList.contains('loaded'));
    },

    // { before }: the sidebar's first block, inside its sticky part.
    section() {
      const found = viewer();
      let block = found && found.pane.querySelector('[data-testid^="sidebar-"]');
      while (block && block.parentElement !== found.pane && block.parentElement.dataset.testid !== 'sticky-sidebar') {
        block = block.parentElement;
      }
      return block ? { before: block } : null;
    },

    // The elements an icon button goes before: every Copy link of the header (GitHub draws several and hides those not
    // in use) while the sidebar is below the text.
    icons() {
      const found = viewer();
      const text = found && found.top.querySelector('[data-testid="issue-viewer-issue-container"]');
      if (!text || found.pane.getBoundingClientRect().left >= text.getBoundingClientRect().right) return [];
      return [...found.top.querySelectorAll(`${HEADER}, ${STICKY_HEADER}`)].flatMap((header) => {
        if (header.matches(STICKY_HEADER) && header.closest('[role="dialog"]') && innerWidth < STICKY_PANEL_MIN) return [];
        return [...header.querySelectorAll('[data-component="Tooltip"][aria-label="Copy link"]')]
          .map((tooltip) => tooltip.previousElementSibling)
          .filter((button) => button && button.tagName === 'BUTTON');
      });
    },
  };
})();
