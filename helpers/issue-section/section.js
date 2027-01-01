// Percolator's section in an issue's page (ADR 0073, 0074): draws what the connection says at the places the site found.
// Runs in an isolated world and draws in closed shadow roots. The page is untrusted: it may remove, hide or imitate all
// of this and learn what it says. Everything from outside is set as text, never as HTML.
//
// site        { issue() -> key | null, ready(), section() -> { before } | null, icons() -> [element] }
// connection  { ask(key | null), act({ action: 'show' | 'start' | 'open', issue, x, y, key }) }
//   ask: the address names another issue. act: a click at fractions of the view, `key` when a key made it. The
//   receiver decides whether a person clicked; this script can't know.
// Returns { update(state | null), stop() }.
// state       { issue, session?: { name, status, detail?, outcome?, more?, own? }, closed?, notice? }: null draws nothing, no
//   session offers Start Session. `own`: the tab belongs to that session, so there is nothing to show. Only extensions have
//   the last two (ADR 0076): `closed`: the app isn't running, so whether there is a session is unknown; `notice`: a line.
globalThis.percolatorSection = (site, connection) => {
  const LIMIT = 10; // redraws the page may force in WINDOW ms before the script gives up
  const WINDOW = 2000;
  // Percolator's logo as in the menu bar (resources/brand/menubar): its outline and three dots, y and radius.
  const LOGO = 'M569,322C536.989,322 511,296.011 511,264C511,231.989 536.989,206 569,206L603,206C793.085,206 875,350.94 875,484C875,563.423 847.473,623.163 801.639,663.867C757.722,702.869 695.004,725 617,725L507,725C502.005,725 497.729,724.499 494.849,726.771C489.197,731.231 491,740.003 491,750L491,800C491,832.011 465.011,858 433,858C400.989,858 375,832.011 375,800L375,750C375,707.642 386.948,674.629 406.702,651.414C428.605,625.672 460.936,609 507,609L617,609C662.011,609 699.27,599.638 724.611,577.133C748.036,556.33 759,524.592 759,484C759,407.058 712.917,322 603,322L569,322Z';
  const DOTS = [[264, 33], [380, 39], [520, 55]];
  const text = { title: 'Percolator', show: 'Show Session', start: 'Start Session', open: 'Open in Percolator' };
  const sectionStyle = `:host{all:initial;display:block}
    .s{font:12px/1.5 system-ui;color:var(--fgColor-default,CanvasText);padding:0 0 16px;margin:0 8px 16px;border-bottom:1px solid var(--borderColor-muted,GrayText)}
    .h{font-weight:600;color:var(--fgColor-muted,GrayText);margin:0 0 8px}
    .n,.d{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.n{font-weight:600}.d{color:var(--fgColor-muted,GrayText)}
    .w{margin-top:8px;color:var(--fgColor-muted,GrayText)}
    button{font:500 12px/20px system-ui;margin-top:8px;padding:3px 12px;width:100%;box-sizing:border-box;border-radius:6px;cursor:pointer;color:var(--button-default-fgColor-rest,ButtonText);background:var(--button-default-bgColor-rest,ButtonFace);border:1px solid var(--button-default-borderColor-rest,GrayText)}
    button:hover{background:var(--button-default-bgColor-hover,ButtonFace)}button:focus-visible{outline:2px solid var(--focus-outlineColor,Highlight)}`;
  const iconStyle = `:host{all:initial;display:block;flex:none}
    button{all:unset;box-sizing:border-box;position:relative;display:grid;place-items:center;width:32px;height:32px;border-radius:6px;cursor:pointer;color:var(--fgColor-muted,GrayText)}
    button:hover{background:var(--button-invisible-bgColor-hover,rgba(128,128,128,.15))}button:focus-visible{outline:2px solid var(--focus-outlineColor,Highlight)}
    i{position:absolute;right:5px;top:5px;width:8px;height:8px;border-radius:50%;background:var(--fgColor-success,green);box-shadow:0 0 0 2px var(--bgColor-default,Canvas)}`;

  let state = null; // what the connection said last
  let drawn = null; // the state on screen, as JSON
  let asked;
  let section = null;
  let written; // the state in `section`, as JSON: older than `drawn` while the sidebar is gone
  const icons = new Map(); // the site's button -> our icon before it
  let forced = [];
  let started = false;
  let stopped = false;

  const element = (tag, className, content) => {
    const made = document.createElement(tag);
    if (className) made.className = className;
    if (content) made.textContent = content;
    return made;
  };

  const host = (role) => {
    const made = document.createElement('div');
    made.setAttribute('role', role);
    made.setAttribute('aria-label', text.title);
    return { host: made, root: made.attachShadow({ mode: 'closed' }) };
  };

  const action = () => (state.closed ? 'open' : state.session ? 'show' : 'start');

  const button = (label) => {
    const made = element('button', '', label);
    const { issue } = state;
    const does = action();
    made.addEventListener('click', (event) => {
      if (!event.isTrusted || stopped) return;
      // The point as shown: a pinched page is scaled and moved inside the view. innerWidth, as a scrollbar is in the view too.
      const view = visualViewport;
      connection.act({
        action: does, issue, key: event.detail === 0,
        x: ((event.clientX - view.offsetLeft) * view.scale) / innerWidth, y: ((event.clientY - view.offsetTop) * view.scale) / innerHeight,
      });
    });
    return made;
  };

  const drawSection = () => {
    section = section || host('region');
    const box = element('div', 's');
    const { session } = state;
    box.append(element('div', 'h', text.title));
    if (session) {
      box.append(element('div', 'n', session.name), element('div', 'd', [session.status, session.detail].filter(Boolean).join(' · ')));
      if (session.outcome) box.append(element('div', 'd', session.outcome));
      if (session.more) box.append(element('div', 'd', session.more));
    }
    if (!session || !session.own) box.append(button(text[action()]));
    if (state.notice) box.append(element('div', 'w', state.notice));
    written = JSON.stringify(state);
    section.root.replaceChildren(element('style', '', sectionStyle), box);
  };

  const shape = (tag, attributes) => {
    const made = document.createElementNS('http://www.w3.org/2000/svg', tag);
    for (const [name, value] of Object.entries(attributes)) made.setAttribute(name, value);
    return made;
  };

  const makeIcon = () => {
    const made = host('group');
    const { session } = state;
    const control = button('');
    const svg = shape('svg', { viewBox: '5.3 0 75 75', width: 16, height: 16, fill: 'currentColor', 'aria-hidden': 'true' });
    const drop = shape('g', { transform: 'matrix(0.102281,0,0,0.102281,-23.6132,-16.8415)' });
    drop.append(shape('path', { d: LOGO }), ...DOTS.map(([cy, radius]) => shape('circle', { cx: 433, cy, r: radius })));
    svg.append(drop);
    control.append(svg);
    if (session) control.append(element('i'));
    control.title = session ? `${text.show}: ${session.name}` : text[action()];
    control.setAttribute('aria-label', control.title);
    made.root.append(element('style', '', iconStyle), control);
    return made.host;
  };

  const clear = () => {
    if (section) section.host.remove();
    for (const icon of icons.values()) icon.remove();
    icons.clear();
    drawn = null;
  };

  // Puts everything in its place; true when something had to move although nothing new was to be drawn.
  const place = () => {
    const fresh = JSON.stringify(state) !== drawn;
    const at = site.section();
    const wanted = state.session && state.session.own ? [] : site.icons();
    let moved = false;
    if (fresh) {
      for (const icon of icons.values()) icon.remove();
      icons.clear();
    }
    if (!at) {
      if (section) section.host.remove();
    } else {
      if (written !== JSON.stringify(state)) drawSection();
      if (!section.host.isConnected || section.host.nextElementSibling !== at.before) {
        at.before.before(section.host);
        moved = true;
      }
    }
    for (const [before, icon] of icons) {
      if (wanted.includes(before)) continue;
      icon.remove();
      icons.delete(before);
    }
    for (const before of wanted) {
      const icon = icons.get(before) || makeIcon();
      icons.set(before, icon);
      if (icon.nextElementSibling === before) continue;
      before.before(icon);
      moved = true;
    }
    drawn = at || wanted.length ? JSON.stringify(state) : null;
    return moved && !fresh;
  };

  const sync = () => {
    if (stopped || !started) return;
    const issue = site.issue();
    if (issue !== asked) {
      asked = issue;
      forced = [];
      connection.ask(issue);
    }
    if (!state || state.issue !== issue) return clear();
    if (!place()) return;
    const now = performance.now();
    forced = [...forced.filter((time) => now - time < WINDOW), now];
    if (forced.length > LIMIT) stop();
  };

  const start = () => {
    if (started || stopped || !site.ready()) return;
    started = true;
    observer.disconnect();
    observer.observe(document, { childList: true, subtree: true });
    sync();
  };
  const changed = () => (started ? sync() : start());
  const observer = new MutationObserver(changed);
  const resized = new ResizeObserver(changed);

  const stop = () => {
    stopped = true;
    observer.disconnect();
    resized.disconnect();
    removeEventListener('load', changed);
    removeEventListener('popstate', changed);
    if (globalThis.navigation) navigation.removeEventListener('currententrychange', changed);
    clear();
  };

  observer.observe(document, { childList: true, subtree: true, attributes: true, attributeFilter: ['class'] });
  resized.observe(document.documentElement);
  addEventListener('load', changed);
  addEventListener('popstate', changed);
  if (globalThis.navigation) navigation.addEventListener('currententrychange', changed);
  start();
  return {
    update(next) {
      state = next;
      changed();
    },
    stop,
  };
};
