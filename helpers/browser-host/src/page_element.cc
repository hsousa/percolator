#include "page_element.h"

#include <cmath>
#include <cstdio>

#include "protocol.h"
#include "utf8.h"

namespace pbh {
namespace {

// The lookup, `(q) => JSON text`. It runs in an isolated world: its built-ins are the world's own, but the DOM is the
// page's. A form control or image named like a DOM property hides that property (`form.parentNode`), so every property
// is read through its prototype. An element of a same-origin frame belongs to another realm: never `instanceof`.
constexpr const char* kScript = R"JS((q) => {
  const find = (C, k) => {
    for (let p = C.prototype; p; p = Object.getPrototypeOf(p)) {
      const d = Object.getOwnPropertyDescriptor(p, k);
      if (d) return d;
    }
  };
  const get = (C, k) => { const g = find(C, k).get; return (n) => g.call(n); };
  const fn = (C, k) => { const f = find(C, k).value; return (n, ...a) => f.apply(n, a); };
  const nodeType = get(Node, 'nodeType'), parentNode = get(Node, 'parentNode'), childNodes = get(Node, 'childNodes');
  const nodeValue = get(Node, 'nodeValue'), textContent = get(Node, 'textContent'), ownerDocument = get(Node, 'ownerDocument');
  const rootOf = fn(Node, 'getRootNode');
  const localName = get(Element, 'localName'), namespace = get(Element, 'namespaceURI'), shadowOf = get(Element, 'shadowRoot');
  const slotOf = get(Element, 'assignedSlot'), attr = fn(Element, 'getAttribute'), rect = fn(Element, 'getBoundingClientRect');
  const visible = fn(Element, 'checkVisibility');
  const clientLeft = get(Element, 'clientLeft'), clientTop = get(Element, 'clientTop');
  const clientWidth = get(Element, 'clientWidth'), clientHeight = get(Element, 'clientHeight');
  const offsetWidth = get(HTMLElement, 'offsetWidth'), offsetHeight = get(HTMLElement, 'offsetHeight');
  const hostOf = get(ShadowRoot, 'host'), viewOf = get(Document, 'defaultView'), docElement = get(Document, 'documentElement');
  const designMode = get(Document, 'designMode'), isEditable = get(HTMLElement, 'isContentEditable');
  const assignedNodes = fn(HTMLSlotElement, 'assignedNodes');
  const inputType = get(HTMLInputElement, 'type');
  const kind = { 1: Element, 9: Document, 11: DocumentFragment };
  const per = (make, k) => {
    const m = {};
    for (const t in kind) m[t] = make(kind[t], k);
    return (n, ...a) => m[nodeType(n)](n, ...a);
  };
  const children = per(get, 'children'), query = per(fn, 'querySelector'), queryAll = per(fn, 'querySelectorAll');
  const docAt = fn(Document, 'elementFromPoint'), shadowAt = fn(ShadowRoot, 'elementFromPoint');

  const html = (el, ...names) => namespace(el) === 'http://www.w3.org/1999/xhtml' && names.includes(localName(el));
  const SKIP = ['script', 'style', 'noscript', 'template', 'head', 'link', 'meta', 'title', 'base'];
  const clip = (s, n) => {
    s = String(s || '').replace(/\s+/g, ' ').trim();
    return s.length > n ? s.slice(0, n - 1) + '\u2026' : s;
  };
  const num = (n) => String(Math.round(n * 1e6) / 1e6);

  // The document of a same-origin frame; null for anything else, another site's frame included.
  const frameDoc = (el) => {
    try {
      if (html(el, 'iframe')) return get(HTMLIFrameElement, 'contentDocument')(el);
      if (html(el, 'frame')) return get(HTMLFrameElement, 'contentDocument')(el);
    } catch {}
    return null;
  };
  const frameOf = (doc) => {
    try {
      const f = viewOf(doc).frameElement;
      return f && frameDoc(f) === doc ? f : null;
    } catch { return null; }
  };
  // The element around `el` as shown: through slots, shadow roots and same-origin frames.
  const up = (el) => {
    let n = slotOf(el) || parentNode(el);
    for (let i = 0; n && i < 64; i++) {
      const t = nodeType(n);
      if (t === 9) return n === document ? null : frameOf(n);
      if (t === 11) { try { return hostOf(n); } catch { return null; } }
      if (!html(n, 'slot')) return n;
      n = slotOf(n) || parentNode(n);
    }
    return null;
  };
  const inside = (el) => {
    const doc = frameDoc(el);
    if (doc) return docElement(doc) ? [docElement(doc)] : [];
    const out = [];
    for (const c of children(shadowOf(el) || el)) {
      const shown = html(c, 'slot') ? [...assignedNodes(c, { flatten: true })].filter((n) => nodeType(n) === 1) : [c];
      for (const s of shown) if (!SKIP.includes(localName(s))) out.push(s);
    }
    return out;
  };

  // Where a frame's content lies in its own document, and its scale. null when a rectangle cannot say it (rotated,
  // skewed, 3D): such a frame counts as one element.
  const frameBox = (f, doc) => {
    const view = viewOf(doc), own = ownerDocument(f);
    if (!view || !view.innerWidth || !view.innerHeight || !offsetWidth(f) || !offsetHeight(f)) return null;
    for (let n = f; n && ownerDocument(n) === own; n = up(n)) {
      const s = getComputedStyle(n);
      if (s.rotate !== 'none' || s.offsetPath !== 'none') return null;
      if (s.scale !== 'none' && s.scale.split(' ').some((v) => !(parseFloat(v) > 0))) return null;
      if (s.transform !== 'none') {
        const m = new DOMMatrixReadOnly(s.transform);
        if (!m.is2D || m.b || m.c || m.a <= 0 || m.d <= 0) return null;
      }
    }
    const r = rect(f), s = getComputedStyle(f), kx = r.width / offsetWidth(f), ky = r.height / offsetHeight(f);
    const pl = parseFloat(s.paddingLeft) || 0, pt = parseFloat(s.paddingTop) || 0;
    const w = (clientWidth(f) - pl - (parseFloat(s.paddingRight) || 0)) * kx;
    const h = (clientHeight(f) - pt - (parseFloat(s.paddingBottom) || 0)) * ky;
    if (!(w > 0 && h > 0)) return null;
    return { x: r.left + (clientLeft(f) + pl) * kx, y: r.top + (clientTop(f) + pt) * ky, w, h,
             kx: w / view.innerWidth, ky: h / view.innerHeight };
  };

  // The view: what a pinch zoom leaves visible.
  const vv = visualViewport, zoom = (vv && vv.scale) || 1;
  const W = innerWidth / zoom, H = innerHeight / zoom, X = vv ? vv.offsetLeft : 0, Y = vv ? vv.offsetTop : 0;

  const hit = () => {
    // The far edge itself is outside the view (and Chromium rounds the point).
    let x = X + Math.min(q.x * W, W - 1), y = Y + Math.min(q.y * H, H - 1), scope = document, last = null;
    for (let i = 0; i < 64; i++) {
      const shadow = nodeType(scope) === 11;
      const el = shadow ? shadowAt(scope, x, y) : docAt(scope, x, y);
      if (!el || el === last || (shadow && rootOf(el) !== scope)) break;
      last = el;
      const root = shadowOf(el);
      if (root) { scope = root; continue; }
      const doc = frameDoc(el), box = doc && frameBox(el, doc);
      if (!box || x < box.x || y < box.y || x >= box.x + box.w || y >= box.y + box.h) break;
      x = (x - box.x) / box.kx;
      y = (y - box.y) / box.ky;
      scope = doc;
    }
    return last;
  };

  const place = (el) => {
    const r = rect(el);
    let b = { l: r.left, t: r.top, r: r.right, b: r.bottom };
    let shown = visible(el, { checkVisibilityCSS: true }) && (r.width > 0 || r.height > 0);
    for (let doc = ownerDocument(el), i = 0; doc !== document; i++) {
      const f = i < 64 ? frameOf(doc) : null, box = f && frameBox(f, doc);
      if (!box) return null;
      b = { l: box.x + b.l * box.kx, t: box.y + b.t * box.ky, r: box.x + b.r * box.kx, b: box.y + b.b * box.ky };
      shown = shown && visible(f, { checkVisibilityCSS: true }) &&
        b.r > box.x && b.b > box.y && b.l < box.x + box.w && b.t < box.y + box.h;
      doc = ownerDocument(f);
    }
    shown = shown && b.r > X && b.b > Y && b.l < X + W && b.t < Y + H;
    return { x: num((b.l - X) / W), y: num((b.t - Y) / H), w: num((b.r - b.l) / W), h: num((b.b - b.t) / H), shown: shown ? '1' : '0' };
  };

  // Selectors. A name a build tool or framework made up changes from build to build: not worth selecting by.
  const steady = (s) => s && s.length <= 80 && !/[\x00-\x1f\x7f]|\d{3,}|^[_:]|:|^(css|sc|jsx|emotion|svelte)-|[a-z]\d+[a-z]|\d[a-z]+\d/i.test(s);
  const only = (root, sel, el) => { try { const l = queryAll(root, sel); return l.length === 1 && l[0] === el; } catch { return false; } };
  const quoted = (s) => '"' + s.replace(/["\\]/g, '\\$&') + '"';
  const step = (el, root, plain) => {
    const tag = CSS.escape(localName(el));
    for (const a of ['data-testid', 'data-test-id', 'data-test', 'data-cy', 'data-qa']) {
      const v = attr(el, a);
      if (!v || v.length > 80 || /[\x00-\x1f\x7f]/.test(v)) continue;
      const s = '[' + a + '=' + quoted(v) + ']';
      if (only(root, s, el)) return [s, true];
    }
    const id = attr(el, 'id');
    if (steady(id) && only(root, '#' + CSS.escape(id), el)) return ['#' + CSS.escape(id), true];
    const name = plain ? '' : attr(el, 'name');
    let s = plain ? tag : tag + (attr(el, 'class') || '').split(/\s+/).filter(steady).slice(0, 2).map((c) => '.' + CSS.escape(c)).join('');
    if (html(el, 'input', 'select', 'textarea', 'button', 'form') && steady(name)) s += '[name=' + quoted(name) + ']';
    if (s !== tag && only(root, s, el)) return [s, true];
    const p = parentNode(el);
    const same = p ? [...children(p)].filter((c) => localName(c) === localName(el)) : [];
    return [same.length > 1 ? s + ':nth-of-type(' + (same.indexOf(el) + 1) + ')' : s, false];
  };
  const selectorIn = (el, root, plain) => {
    const parts = [];
    for (let n = el, i = 0; n && nodeType(n) === 1; n = parentNode(n), i++) {
      const [s, anchor] = step(n, root, plain);
      parts.unshift(s);
      if (anchor || only(root, parts.join(' > '), el)) break;
    }
    const s = parts.join(' > ');
    if (!plain && s.length > 500) return selectorIn(el, root, true);  // deep without a name: positions only
    return [s, ':host > ' + s].find((c) => only(root, c, el)) || '';
  };
  const path = (el) => {
    const hops = [];
    for (let n = el; n; ) {
      const root = rootOf(n), s = selectorIn(n, root);
      if (!s) return [];
      hops.unshift(s);
      if (root === document) return hops;
      n = nodeType(root) === 11 ? hostOf(root) : frameOf(root);
    }
    return [];
  };
  const resolve = (hops) => {
    let scope = document, el = null;
    for (const s of hops) {
      if (!scope) return null;
      try { el = query(scope, s); } catch { return null; }
      if (!el) return null;
      scope = shadowOf(el) || frameDoc(el);
    }
    return el;
  };

  // Form fields. Their values are the person's: only whether there is one is ever looked at.
  const fieldish = (n) => {
    if (html(n, 'input', 'textarea', 'select', 'option', 'optgroup', 'datalist')) return true;
    try { return isEditable(n); } catch { return false; }
  };
  const fieldAround = (el) => {
    let found = null;
    for (let n = el; n; n = up(n)) {
      if (html(n, 'input', 'textarea', 'select')) return n;  // its own field, also in an editable box
      if (fieldish(n)) found = n; else if (found) break;
    }
    return found;
  };
  const secret = (n) => html(n, 'input') && (inputType(n) === 'password' || /password|one-time-code|cc-csc/i.test(attr(n, 'autocomplete') || ''));
  const state = (n) => {
    if (!n) return '';
    if (secret(n)) return 'password';
    let some;
    if (html(n, 'input')) {
      const t = inputType(n);
      if (['button', 'submit', 'reset', 'image'].includes(t)) return '';
      some = ['checkbox', 'radio'].includes(t) ? get(HTMLInputElement, 'checked')(n) : get(HTMLInputElement, 'value')(n).length > 0;
    } else if (html(n, 'textarea')) some = get(HTMLTextAreaElement, 'value')(n).length > 0;
    else if (html(n, 'select')) some = get(HTMLSelectElement, 'value')(n).length > 0;
    else some = textContent(n).trim().length > 0;
    return some ? 'filled' : 'empty';
  };

  // Shown text, without what is in form fields and frames.
  const textOf = (el, max) => {
    if (fieldAround(el)) return '';
    let out = '', left = 1500;
    const walk = (n, depth) => {
      if (--left < 0 || depth > 100 || out.length > max * 2) return;
      const t = nodeType(n);
      if (t === 3) { out += nodeValue(n).slice(0, 4000).replace(/\s+/g, ' ').slice(0, max * 2); return; }
      if (t !== 1 || SKIP.includes(localName(n)) || fieldish(n) || html(n, 'iframe', 'frame', 'object')) return;
      if (n !== el && !html(n, 'slot') && !visible(n, { checkVisibilityCSS: true }) && getComputedStyle(n).display !== 'contents') return;
      const inline = getComputedStyle(n).display.startsWith('inline');
      if (!inline) out += ' ';
      for (const c of html(n, 'slot') ? assignedNodes(n, { flatten: true }) : childNodes(shadowOf(n) || n)) walk(c, depth + 1);
      if (!inline) out += ' ';
    };
    walk(el, 0);
    return clip(out, max);
  };
  const labelOf = (el, field) => {
    if (field && field !== el) return '';  // what is in an editable box was typed there, its attributes too
    const root = rootOf(el), all = [];
    for (const id of (attr(el, 'aria-labelledby') || '').split(/\s+/).filter(Boolean).slice(0, 4)) {
      const by = query(root, '#' + CSS.escape(id));
      if (by) all.push(textOf(by, 200));
    }
    const named = all.join(' ').trim() || attr(el, 'aria-label');
    if (named && named.trim()) return clip(named, 200);
    if (field === el && html(el, 'input', 'textarea', 'select')) {
      const id = attr(el, 'id');
      let l = id ? query(root, 'label[for=' + quoted(id).replace(/\n/g, '\\a ') + ']') : null;
      for (let n = up(el); n && !l; n = up(n)) if (html(n, 'label')) l = n;
      const s = l ? textOf(l, 200) : '';
      if (s) return s;
      if (secret(el)) return clip(attr(el, 'name'), 200);
    }
    return clip(attr(el, 'alt') || attr(el, 'title') || attr(el, 'placeholder'), 200);
  };
  const roleOf = (el) => {
    const r = (attr(el, 'role') || '').trim().split(/\s+/)[0];
    if (r) return r;
    if (namespace(el) !== 'http://www.w3.org/1999/xhtml') return localName(el) === 'svg' ? 'img' : '';
    const tag = localName(el);
    if (tag === 'a') return attr(el, 'href') === null ? '' : 'link';
    if (tag === 'input') {
      return { button: 'button', submit: 'button', reset: 'button', image: 'button', checkbox: 'checkbox', radio: 'radio',
               range: 'slider', number: 'spinbutton', search: 'searchbox', text: 'textbox', email: 'textbox', tel: 'textbox',
               url: 'textbox' }[inputType(el)] || '';
    }
    if (/^h[1-6]$/.test(tag)) return 'heading';
    return { button: 'button', img: 'img', textarea: 'textbox', select: 'combobox', nav: 'navigation', main: 'main',
             header: 'banner', footer: 'contentinfo', aside: 'complementary', ul: 'list', ol: 'list', li: 'listitem',
             table: 'table', tr: 'row', td: 'cell', th: 'columnheader', dialog: 'dialog', form: 'form', article: 'article',
             p: 'paragraph', option: 'option' }[tag] || '';
  };

  // Short HTML built from named attributes only: a value, an unknown data attribute or a handler never gets in, for the
  // element or for anything inside it.
  const KEEP = ['id', 'class', 'name', 'type', 'role', 'href', 'src', 'alt', 'title', 'placeholder', 'for', 'action', 'method',
                'aria-label', 'data-testid', 'data-test-id', 'data-test', 'data-cy', 'data-qa', 'disabled', 'required'];
  const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
  const open = (el, typed) => {
    let s = '<' + localName(el);
    for (const k of secret(el) || typed ? ['name', 'type'] : KEEP) {
      let v = attr(el, k);
      if (v === null) continue;
      if (['href', 'src', 'action'].includes(k)) {
        v = v.trim().replace(/^([a-z][a-z0-9+.-]*:)?([\\/]{2})[^\\/?#]*@/i, '$1$2');
        if (/^(data|blob|javascript):/i.test(v)) v = v.slice(0, v.indexOf(':') + 1) + '\u2026';
      }
      s += ' ' + k + (v === '' ? '' : '="' + esc(clip(v, 120)).replace(/"/g, '&quot;') + '"');
    }
    return s + '>';
  };
  const htmlOf = (el, max) => {
    let out = '', left = 400;
    const walk = (n, depth) => {
      if (out.length > max || --left < 0) return;
      const t = nodeType(n);
      if (t === 3) { out += esc(nodeValue(n).slice(0, 4000).replace(/\s+/g, ' ')); return; }
      if (t !== 1 || SKIP.includes(localName(n))) return;
      out += open(n);
      if (html(n, 'input', 'img', 'br', 'hr', 'source', 'wbr', 'col', 'area', 'embed', 'track')) return;
      if (depth > 30 || fieldish(n) || html(n, 'iframe', 'frame', 'object') || localName(n) === 'svg') out += '\u2026';
      else for (const c of childNodes(n)) walk(c, depth + 1);
      out += '</' + localName(n) + '>';
    };
    walk(el, 0);
    return clip(out, max);
  };

  const STYLES = ['display', 'position', 'width', 'height', 'margin', 'padding', 'color', 'background-color', 'background-image',
                  'font-family', 'font-size', 'font-weight', 'line-height', 'letter-spacing', 'text-align', 'text-transform',
                  'border', 'border-radius', 'box-shadow', 'opacity', 'transform', 'overflow', 'z-index', 'gap', 'flex-direction',
                  'justify-content', 'align-items', 'grid-template-columns'];
  const DEFAULTS = { display: 'inline', position: 'static', opacity: '1', 'text-align': 'start', overflow: 'visible',
                     'font-weight': '400', 'flex-direction': 'row' };
  const stylesOf = (el) => {
    const cs = getComputedStyle(el), out = [];
    for (const k of STYLES) {
      const v = cs.getPropertyValue(k);
      if (!v || v === DEFAULTS[k] || ['none', 'normal', 'auto', '0px', 'rgba(0, 0, 0, 0)'].includes(v)) continue;
      if (k === 'border' && /^0px/.test(v)) continue;
      out.push(k + ': ' + clip(v.replace(/url\([^)]*\)/g, 'url(\u2026)'), 150));
    }
    return out;
  };

  const out = { url: location.href, vw: num(W), vh: num(H), sx: num(scrollX + X), sy: num(scrollY + Y), found: '0' };
  const reply = () => {
    for (const k in out) out[k] = String(out[k]).toWellFormed();
    return JSON.stringify(out);
  };
  let el = q.selector ? resolve(q.selector) : hit();
  if (el && q.move === 'parent') el = up(el);
  else if (el && q.move === 'child') {
    const all = fieldish(el) ? [] : inside(el);
    let under = null;
    if ('x' in q) for (under = hit(); under && up(under) !== el; ) under = up(under);
    el = (all.includes(under) && under) || all.find((c) => { const r = rect(c); return r.width > 0 || r.height > 0; }) || all[0] || null;
  }
  const at = el && place(el);
  if (!at) return reply();
  let field = fieldAround(el);
  if (!field && designMode(ownerDocument(el)) === 'on') field = docElement(ownerDocument(el));
  const s = state(field), hidden = s === 'password';
  Object.assign(out, at, {
    found: '1', selector: JSON.stringify(path(el).map((p) => p.toWellFormed())), tag: localName(el), role: clip(roleOf(el), 60),
    label: labelOf(el, field), text: field ? '' : textOf(el, 200), html: hidden ? '' : field && field !== el ? open(el, true) + '\u2026' : htmlOf(el, 600),
    frame: html(el, 'iframe', 'frame') && !frameDoc(el) ? '1' : '0', field: s,
    styles: JSON.stringify(hidden ? [] : stylesOf(el).map((p) => p.toWellFormed())) });
  return reply();
})JS";

// Largest page coordinate / scroll offset kept (CSS px); fractions are far smaller.
constexpr double kMaxElementNumber = 1e9;

bool Breaks(uint32_t cp) {
  return cp <= 0x20 || (cp >= 0x7F && cp <= 0xA0) || cp == 0x200E || cp == 0x200F || (cp >= 0x2028 && cp <= 0x202E) ||
         (cp >= 0x2066 && cp <= 0x2069) || cp == 0xFEFF;
}

// One line: runs of white space, control characters, line separators and direction marks become one space; cut to `max`
// bytes at a code point.
std::string OneLine(std::string_view s, size_t max) {
  std::string out;
  bool space = false;
  for (size_t i = 0; i < s.size();) {
    size_t start = i;
    uint32_t cp = 0;
    if (!utf8::Next(s, i, cp) || Breaks(cp)) {
      space = !out.empty();
      continue;
    }
    if (out.size() + (space ? 1 : 0) + (i - start) > max) break;
    if (space) out.push_back(' ');
    space = false;
    out.append(s.substr(start, i - start));
  }
  return out;
}

bool HasControl(std::string_view s) {
  for (size_t i = 0; i < s.size();) {
    uint32_t cp = 0;
    if (!utf8::Next(s, i, cp) || (cp != 0x20 && Breaks(cp))) return true;
  }
  return false;
}

std::string JsonList(const std::vector<std::string>& items) {
  std::string out = "[";
  for (const std::string& s : items) {
    if (out.size() > 1) out.push_back(',');
    out += JsonQuote(s);
  }
  return out + "]";
}

std::optional<std::vector<std::string>> SelectorPath(const std::string& json) {
  std::vector<std::string> hops;
  if (!ParseStringArray(json, kMaxElementHops, kMaxElementSelector, &hops) || hops.empty()) return std::nullopt;
  for (const std::string& s : hops) {
    if (s.empty()) return std::nullopt;
  }
  return hops;
}

std::string Value(const ArgMap& m, const char* key) {
  auto it = m.find(key);
  return it == m.end() ? "" : it->second;
}

std::string Decimal(double v) {
  char buf[40];
  std::snprintf(buf, sizeof buf, "%.17g", v);
  return buf;
}

}  // namespace

std::optional<ElementLookup> ElementArgs(const ArgMap& args) {
  ElementLookup l;
  size_t used = 0;
  bool has_x = false, has_y = false;
  if (!NumArg(args, "x", &l.x, &has_x) || !NumArg(args, "y", &l.y, &has_y) || has_x != has_y) return std::nullopt;
  if (has_x) {
    if (!(l.x >= 0 && l.x <= 1 && l.y >= 0 && l.y <= 1)) return std::nullopt;
    l.has_point = true;
    used += 2;
  }
  if (auto it = args.find("selector"); it != args.end()) {
    std::optional<std::vector<std::string>> hops = SelectorPath(it->second);
    if (!hops) return std::nullopt;
    l.selector = std::move(*hops);
    used++;
  }
  if (auto it = args.find("move"); it != args.end()) {
    if (it->second == "parent") l.move = ElementLookup::Move::Parent;
    else if (it->second == "child") l.move = ElementLookup::Move::Child;
    else return std::nullopt;
    used++;
  }
  if (auto it = args.find("hover"); it != args.end()) {
    if (it->second != "true") return std::nullopt;
    l.hover = true;
    used++;
  }
  if (used != args.size()) return std::nullopt;
  if (l.selector.empty()) {
    if (!l.has_point || l.move != ElementLookup::Move::None) return std::nullopt;
  } else if (l.hover || (l.has_point && l.move != ElementLookup::Move::Child)) {
    return std::nullopt;
  }
  return l;
}

std::string ElementScript(const ElementLookup& l) {
  std::string q;
  if (l.has_point) q += "\"x\":" + Decimal(l.x) + ",\"y\":" + Decimal(l.y);
  if (!l.selector.empty()) q += (q.empty() ? "" : ",") + ("\"selector\":" + JsonList(l.selector));
  if (l.move == ElementLookup::Move::Parent) q += ",\"move\":\"parent\"";
  if (l.move == ElementLookup::Move::Child) q += ",\"move\":\"child\"";
  return std::string("(") + kScript + ")({" + q + "})";
}

std::optional<ArgMap> CleanElement(const std::string& json) {
  ArgMap raw, out;
  if (!ParseStringObject(json, &raw)) return std::nullopt;
  auto number = [&](const char* key, bool positive) {
    double v = 0;
    bool present = false;
    if (!NumArg(raw, key, &v, &present) || !present || std::fabs(v) > kMaxElementNumber || (positive && v < 0)) return false;
    out[key] = raw[key];
    return true;
  };
  const std::string found = Value(raw, "found");
  if (found != "0" && found != "1") return std::nullopt;
  if (!number("vw", true) || !number("vh", true) || !number("sx", false) || !number("sy", false)) return std::nullopt;
  const std::string url = StripUserInfo(Value(raw, "url"));
  out["url"] = url.size() > kMaxElementUrl || HasControl(url) ? "" : url;
  out["found"] = found;
  if (found == "0") return out;

  if (!number("x", false) || !number("y", false) || !number("w", true) || !number("h", true)) return std::nullopt;
  out["shown"] = Value(raw, "shown") == "1" ? "1" : "0";
  out["frame"] = Value(raw, "frame") == "1" ? "1" : "0";
  std::string field = Value(raw, "field");
  if (!field.empty() && field != "filled" && field != "empty") field = "password";
  const bool secret = field == "password";
  out["field"] = field;
  out["tag"] = OneLine(Value(raw, "tag"), kMaxElementTag);
  out["role"] = OneLine(Value(raw, "role"), kMaxElementRole);
  out["label"] = OneLine(Value(raw, "label"), kMaxElementLabel);
  out["text"] = field.empty() ? OneLine(Value(raw, "text"), kMaxElementText) : "";
  out["html"] = secret ? "" : OneLine(Value(raw, "html"), kMaxElementHtml);

  std::vector<std::string> hops = SelectorPath(Value(raw, "selector")).value_or(std::vector<std::string>());
  for (const std::string& s : hops) {
    if (HasControl(s)) {
      hops.clear();
      break;
    }
  }
  out["selector"] = JsonList(hops);
  std::vector<std::string> styles, kept;
  if (!secret && ParseStringArray(Value(raw, "styles"), 1024, kMaxLine, &styles)) {
    for (const std::string& s : styles) {
      std::string line = OneLine(s, kMaxElementStyle);
      if (!line.empty() && kept.size() < kMaxElementStyles) kept.push_back(std::move(line));
    }
  }
  out["styles"] = JsonList(kept);
  return out;
}

std::string StripUserInfo(std::string_view url) {
  const size_t colon = url.find(':');
  if (colon == std::string_view::npos || url.substr(colon + 1, 2) != "//") return std::string(url);
  const size_t start = colon + 3;
  const std::string_view authority = url.substr(start, url.find_first_of("/\\?#", start) - start);
  const size_t at = authority.rfind('@');
  if (at == std::string_view::npos) return std::string(url);
  return std::string(url.substr(0, start)) + std::string(url.substr(start + at + 1));
}

HoverLane::Step HoverLane::Offer(uint64_t id) {
  Step s;
  if (!running_) {
    running_ = id;
    stale_ = false;
    s.start = id;
    return s;
  }
  if (waiting_) s.superseded = waiting_;
  else if (!stale_) s.superseded = running_;
  stale_ = true;
  waiting_ = id;
  return s;
}

HoverLane::End HoverLane::Done() {
  End e;
  e.answer = running_ && !stale_;
  e.start = waiting_;
  running_ = waiting_;
  waiting_.reset();
  stale_ = false;
  return e;
}

}  // namespace pbh
