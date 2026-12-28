#include "page_sleep.h"

#include "protocol.h"

namespace pbh {

namespace {

// `:user-valid` / `:user-invalid` match a field the person changed and left (never one a script filled); the one still
// focused matches neither yet. Rich text has no such mark: any text in an editor counts once something was typed.
// Sound no element of these documents can have made (another site's frame, an element never added to the page, Web Audio)
// counts as playing from then on: nothing tells when it ends.
constexpr const char* kScript = R"JS((() => {
  const all = Document.prototype.querySelectorAll, within = DocumentFragment.prototype.querySelectorAll;
  const roots = [document], out = { input: '0', media: '0' };
  let unseen = heard;
  const SKIP = ['hidden', 'submit', 'button', 'reset', 'image'];
  for (let i = 0; i < roots.length; i++) {
    const root = roots[i], find = (s) => (root.nodeType === 9 ? all : within).call(root, s);
    for (const f of find('input:user-valid, input:user-invalid, textarea:user-valid, textarea:user-invalid, select:user-valid, select:user-invalid')) {
      if (SKIP.includes(f.type)) continue;
      if (f.type === 'checkbox' || f.type === 'radio' || f.value) out.input = '1';
    }
    const active = root.activeElement;
    if (active) {
      if (active.localName === 'textarea') { if (active.value) out.input = '1'; }
      else if (active.localName === 'input') {
        if (!SKIP.includes(active.type) && active.type !== 'checkbox' && active.type !== 'radio' && active.value) out.input = '1';
      } else if (active.isContentEditable && active.textContent.trim()) out.input = '1';
    }
    if (typed) for (const e of find('[contenteditable]')) if (e.isContentEditable && e.textContent.trim()) out.input = '1';
    for (const m of find('video, audio')) {
      if (m.muted || m.volume === 0) continue;
      if (!m.paused && !m.ended) out.media = '1';
      if (m.played.length) unseen = false;
    }
    if (root.pictureInPictureElement) out.media = '1';
    for (const e of find('*')) {
      if (e.shadowRoot) roots.push(e.shadowRoot);
      else if (e.localName === 'iframe' || e.localName === 'frame') {
        let doc = null;
        try { doc = e.contentDocument; } catch {}
        if (doc) roots.push(doc);
        else if (typed) out.input = '1';
      }
    }
  }
  if (unseen) out.media = '1';
  return JSON.stringify(out);
})())JS";

}  // namespace

std::string SleepScript(bool typed, bool heard) {
  return std::string("((typed, heard) => ") + kScript + ")(" + (typed ? "true" : "false") + ", " + (heard ? "true" : "false") + ")";
}

std::optional<ArgMap> CleanSleep(const std::string& json) {
  ArgMap raw;
  if (!ParseStringObject(json, &raw) || raw.size() != 2) return std::nullopt;
  for (const char* key : {"input", "media"}) {
    auto it = raw.find(key);
    if (it == raw.end() || (it->second != "0" && it->second != "1")) return std::nullopt;
  }
  return raw;
}

}  // namespace pbh
