# Real-host drive for the browser host (#322): launches the built app with temp run/profile dirs (0700), serves
# tests/page on 127.0.0.1, speaks the NDJSON protocol over the socket and prints PASS/FAIL per check, then
# "FAILURES: none" or the list (exit 1). Leaves no process behind (SIGKILLs leftovers of this run only: command line
# holds this app's path or our socket path).
#   python3 -I helpers/browser-host/tests/drive_host.py "<absolute app path>" helpers/browser-host/tests/page <pbhtool>
# Needs Pillow (PIL) in this interpreter's site-packages: python3 -I ignores the user site (exit 2 without it).
# pbhtool: swiftc -O helpers/browser-host/tests/pbhtool.swift -o <dir>/pbhtool (counts windows by pid, prints `input`
# description args for click/key/scroll). Covers: ready, ctx/title/loading/url, one window per tab, policy (agent/person, file:, link-local,
# page-initiated, 302, agent private hosts), subresource policy (fetch/img/WebSocket per origin, link-local, redirect), cdp (allowlist, #537 site vs committed origin, agent Network.enable refused + no Network.* cdp events,
# agent origin), JS dialogs, popups, downloads, input descriptions (click, typing, scroll, key.unhandled; raw
# rubber band (#345: fling past the page end shifts the stripes), pinch (#345: described magnify raises visualViewport.scale, malformed refused, cancel harmless), type=event, Fn key code, modifier down without its bit, NaN, unknown arg -> invalidRequest + stats input_refused;
# #373 modifier keys alone -> keydown/keyup with left/right code and Caps Lock state, no key.unhandled), two-finger history
# swipe (#374, PBH_SWIPE=1 alone; the page never moves under it, `swipe` events), geometry, zoom, screencast, event rate limits
# (dialog drop + events.dropped, title coalescing), malformed line with id, tab limit, renderer crash, leak check
# (stats devtools/screencasts back to 0), SIGTERM teardown. Remote input (#317, `remoteinput`, tab ri on index.html?remote):
# trusted click, text/selectAll/copy/cut on a field, password copy "", page selection, refusals + input_refused, origin
# stays person (loopback reload loads, no cdp events), #545 modifier keys alone (= the local records incl. keyCode, bad
# forms refused), editing keys + commands (tab rk, PBH_REMOTE_KEYS=1 alone), 1 MiB selection cap, no page yet / destroyed / unknown tab. Media (#317): second connection handshake, per-viewer
# keyframes within each budget, keyframe asks paced, retired sid / unknown tab / destroyed tab / renderer crash ended
# records, queued encode, still page (tests/page/still.html: keyframe, again after stop + restart, second viewer), media
# connection closed while frames flow (cast stops, reconnect works), still picture (#1521). PBH_MEDIA_STRESS=N: only the media rounds, N times. PBH_DISMISS_LOOP=N: after the native helpers are defined, only N rounds of the dismiss block (fresh origin dN.localhost each).
# Native UI (#344, host run with --native-timeout 3, page tests/page/native.html): select hook engaged (stats
# select_hook), parked window (off all displays, invisible, sharing none, AX-hidden when pbhtool is trusted, ctx +
# screencast flow), no viewer = policy for menu/select/file/permission with no event, date/time/colour pickers never
# visible + cancelled (window guard, with and without viewer), viewer attach/detach/re-place, context menu (flattened,
# Reload applied, duplicate ignored, superseded), select held in a nested loop (rect, main thread + cdp + other tab
# live while held, applied through its item; ends on cancel, detach, 3 s timeout, renderer crash, tab destroy, SIGTERM
# at teardown; a second select on the same or another tab refused at once), file (exts, hostile answers, path reaches
# the input, 3 s timeout cancels), permissions (local fonts allowed, stacked geolocation denied at once, geolocation
# denied by the viewer), main-thread liveness while each is pending, tab destroyed with one open, no other foreign
# window during the run.
# Page notes (#1643, PBH_NOTES=1 alone): `element` (shadow roots, frames, fields, hostile page, scroll, zoom, hover, hung
# page, navigation and close during a lookup) and `capture`; the tab stays the person's.
# Sleep (#1666, PBH_SLEEP=1 alone): saved Back/Forward, `sleep.check`, `capture` as JPEG; `background` (#1667).
# Percolator's section in an issue page (#1707, PBH_SECTION=1 alone): drawn only at its address, a person's local and remote
# clicks and keys reported (zoomed, pinched, after a reload and an inspector), an agent's and the page's refused.
# Drags, find, ⌘-keys (PBH_DRAG=1 alone): drags inside the page run through CDP (local and remote input, flick, Escape,
# viewer gone, on another site), never a system drag; `find`; the viewer's editing commands on ⌘-keys.
# Links (#1228): link context menu (Open Link in New Tab -> background popup, Copy Link -> nothing host-side), middle
# click / Cmd-click (background) and Shift-Cmd-click (foreground) popups, the page never navigates.
# Review (#344): scroll on a parked page, context menu + permission timeout and detach, second select refused in the
# broker (log).
# Auth (#341): token on fd 3 (`--token-fd 3`, never argv/env),
# `auth` first (reply consumed), probe connect+close not counted, wrong token closed silently (stats auth_failures 1),
# no --token-fd -> exit 64, second host on the same socket -> exit 75. CDP policy/bounds (#341): evaluate
# `location='file:…'` never loads (measured: no nav.blocked, Chromium stops it in the renderer), dispatchDragEvent with files and dispatchKeyEvent `commands:["paste"]` refused,
# 100 KiB evaluate with a lone surrogate refused (measured: invalidRequest from the JSON parse), audit line (no script text, no
# payload), 30 rapid evaluates -> exactly 20 run / 10 limited (measured, deterministic: pipelined faster than the refill),
# stats cdp_audited/cdp_rate_limited/input_refused, nav/tab.create url > 8 KiB -> blocked malformed, non-cdp line
# > 2 MiB -> invalidRequest with the connection kept.
import base64, functools, http.server, io, json, math, os, queue, secrets, signal, socket, stat, subprocess, sys, tempfile, threading, time
try:
    from PIL import Image
except ImportError:
    print("drive_host.py needs Pillow in this interpreter's site-packages (python3 -I ignores the user site)", file=sys.stderr)
    raise SystemExit(2)

# The startup token travels on fd 3 (as the daemon does): a pipe made first, so its read end is the lowest free fd.
TOKEN = secrets.token_hex(32)
tok_r, tok_w = os.pipe()
if tok_r != 3: raise SystemExit("fd 3 is busy (got %d): run with only stdio open" % tok_r)
os.write(tok_w, (TOKEN + "\n").encode()); os.close(tok_w)

APP, PAGE, TOOL = sys.argv[1], sys.argv[2], sys.argv[3]
EXE = os.path.join(APP, "Contents/MacOS/Percolator Browser Host")
base = tempfile.mkdtemp(prefix="pbhb-", dir="/tmp")
os.chmod(base, 0o700)
run = os.path.join(base, "run"); os.mkdir(run, 0o700)
prof = os.path.join(base, "profile"); os.mkdir(prof, 0o700)
sock = os.path.join(run, "browser-host.sock")
errp = os.path.join(base, "stderr.log"); err = open(errp, "w")
outp = os.path.join(base, "stdout.log"); out = open(outp, "w")

hits = []; cached = {}
SECTION_PAGES = {"/acme/widgets/issues/42": "issue.html", "/orgs/acme/projects/3": "project.html"}
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        self.rfile.read(int(self.headers.get("Content-Length", 0)))
        self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers()
        self.wfile.write(b"<!doctype html><title>posted</title>ok")
    def do_GET(self):
        hits.append(self.path); cached[self.path] = self.headers.get("Cache-Control")
        if self.path.startswith("/hit/"):
            self.send_response(204); self.end_headers(); return
        saved = SECTION_PAGES.get(self.path.split("?")[0])
        if saved:  # GitHub's page as it is once its app has loaded
            with open(os.path.join(PAGE, "../../../issue-section/tests/pages", saved), encoding="utf-8") as f: html = f.read()
            self.send_response(200); self.send_header("Content-Type", "text/html"); self.end_headers()
            self.wfile.write(html.replace("<react-app ", '<react-app class="loaded" ').encode()); return
        if self.path.startswith("/302cross"):
            self.send_response(302)
            self.send_header("Location", "http://a.localhost:%d/index.html?crossed" % self.server.server_address[1])
            self.end_headers(); return
        if self.path.startswith("/302"):
            self.send_response(302); self.send_header("Location", "http://169.254.169.254/"); self.end_headers(); return
        return super().do_GET()
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(H, directory=PAGE))
threading.Thread(target=srv.serve_forever, daemon=True).start()
PORT = srv.server_address[1]
ORIGIN = "http://127.0.0.1:%d" % PORT

fails = []
def check(cond, what):
    print(("PASS " if cond else "FAIL ") + what, flush=True)
    if not cond: fails.append(what)

# This run's processes only: the host's and its helpers' executables live inside APP (argv[0] starts with its path), the
# host's command line also holds our unique socket path. Never a host from another run or worktree, never the shell
# that started this script (its command line holds APP as an argument, not as argv[0]).
APPS = tuple(os.path.join(a, "") for a in {os.path.abspath(APP), os.path.realpath(APP)})
def pids(pat=""):
    r = subprocess.run(["ps", "-axo", "pid=,command="], capture_output=True, text=True)
    found = []
    for line in r.stdout.splitlines():
        pid, _, cmd = line.strip().partition(" ")
        cmd = cmd.lstrip()
        if pid.isdigit() and int(pid) != os.getpid() and pat in cmd and (cmd.startswith(APPS) or sock in cmd):
            found.append(int(pid))
    return found

t0 = time.time()
p = subprocess.Popen([EXE, "--socket", sock, "--profile", prof, "--token-fd", "3", "--native-timeout", "3"], stdout=out, stderr=err,
                     env={"HOME": os.environ["HOME"], "PBH_STALL_SAMPLE": base}, cwd="/", pass_fds=(3,))
os.close(tok_r)
replies, events = {}, queue.Queue()
allev = []
cv = threading.Condition()

def reader(s):
    buf = b""
    while True:
        try: d = s.recv(1 << 20)
        except Exception: d = b""
        if not d: break
        buf += d
        while b"\n" in buf:
            line, buf = buf.split(b"\n", 1)
            m = json.loads(line)
            with cv:
                if "id" in m: replies[m["id"]] = m
                else: allev.append(m)
                cv.notify_all()

nid = [0]
send_lock = threading.Lock()
def req(op, tab=None, timeout=15, **args):
    m = {"op": op, "args": {k: str(v) for k, v in args.items()}}
    if tab: m["tab"] = tab
    with send_lock:
        nid[0] += 1; i = nid[0]; m["id"] = i
        s.sendall((json.dumps(m) + "\n").encode())
    with cv:
        cv.wait_for(lambda: i in replies, timeout)
        return replies.get(i)

def mark():
    with cv: return len(allev)

def wait_event(pred, since=0, timeout=10):
    end = time.time() + timeout
    with cv:
        while True:
            for e in allev[since:]:
                if pred(e): return e
            left = end - time.time()
            if left <= 0: return None
            cv.wait(left)

def ev(name, tab=None, **kv):
    return lambda e: e["event"] == name and (tab is None or e.get("tab") == tab) and all(e["data"].get(k) == v for k, v in kv.items())

def cdp(tab, method, **params):
    r = req("cdp", tab, m=json.dumps({"method": method, "params": params}))
    return r, (json.loads(r["result"]["m"]) if r and r.get("ok") else None)

# Remote editing keys (#317 Task 9b): one row per key = (name, vk, code, key, text, wire mods, AppKit selector the Mac
# viewer's doCommand(by:) gets, command the viewer sends ("" = selector not allowed: insert* stay bare), field,
# expected (value, selStart, selEnd, activeElement id; None = any)). Start: field value KEYS_VALUE, caret 6 (after
# "hello "). Each row measured three ways: remoteinput without commands (what Chromium does from the bare synthetic
# key), the agent cdp Input.dispatchKeyEvent with the AppKit selector as command (Chromium's own behaviour, outside our
# allowlist), remoteinput with the sent command (the fixed path; checked against expected).
# Measured CEF 156 (docs/internals/browser-host.md Remote input): bare works for every row but the ⌘ rows (nothing happens); insertTab /
# insertBacktab as commands type a tab instead of moving focus (so the viewer never sends them).
# PBH_REMOTE_KEYS=1: only ready + t1 + this block (measurement loop).
REMOTE_KEYS = os.environ.get("PBH_REMOTE_KEYS") == "1"
# Modifier keys alone (#373 local, #545 remote), in press order (code, key, remote vk = BrowserRemoteKeyTable) and the
# records wanted: [phase, code, key, CapsLock state, DOM location].
MODIFIER_PRESSES = [("ShiftLeft", "Shift", 16), ("AltLeft", "Alt", 18), ("MetaLeft", "Meta", 91), ("ControlLeft", "Control", 17),
                    ("AltRight", "Alt", 18), ("MetaRight", "Meta", 93), ("ShiftRight", "Shift", 16), ("ControlRight", "Control", 17)]
MODIFIER_WANT = [[d, c, k, False, 1 if c.endswith("Left") else 2] for c, k, _ in MODIFIER_PRESSES for d in ("d", "u")]
MODIFIER_WANT += [["d", "CapsLock", "CapsLock", True, 0], ["u", "CapsLock", "CapsLock", False, 0]]
LOCAL_MODIFIER_KEYS = []  # the local check's records (keyCode included): the remote ones must equal them
KEYS_VALUE = "hello world\nsecond line"
KEY_ROWS = [
    ("Backspace", 8, "Backspace", "Backspace", "", 0, "deleteBackward", "deleteBackward", "ta", ("helloworld\nsecond line", 5, 5, "ta")),
    ("Delete", 46, "Delete", "Delete", "", 0, "deleteForward", "deleteForward", "ta", ("hello orld\nsecond line", 6, 6, "ta")),
    ("ArrowLeft", 37, "ArrowLeft", "ArrowLeft", "", 0, "moveLeft", "moveLeft", "ta", (KEYS_VALUE, 5, 5, "ta")),
    ("ArrowRight", 39, "ArrowRight", "ArrowRight", "", 0, "moveRight", "moveRight", "ta", (KEYS_VALUE, 7, 7, "ta")),
    ("ArrowUp", 38, "ArrowUp", "ArrowUp", "", 0, "moveUp", "moveUp", "ta", (KEYS_VALUE, 0, 0, "ta")),
    ("ArrowDown", 40, "ArrowDown", "ArrowDown", "", 0, "moveDown", "moveDown", "ta", (KEYS_VALUE, 18, 18, "ta")),
    ("Home", 36, "Home", "Home", "", 0, "scrollToBeginningOfDocument", "scrollToBeginningOfDocument", "ta", (KEYS_VALUE, 0, 0, "ta")),
    ("End", 35, "End", "End", "", 0, "scrollToEndOfDocument", "scrollToEndOfDocument", "ta", (KEYS_VALUE, 11, 11, "ta")),
    ("Option+ArrowLeft", 37, "ArrowLeft", "ArrowLeft", "", 4, "moveWordLeft", "moveWordLeft", "ta", (KEYS_VALUE, 0, 0, "ta")),
    ("Option+ArrowRight", 39, "ArrowRight", "ArrowRight", "", 4, "moveWordRight", "moveWordRight", "ta", (KEYS_VALUE, 11, 11, "ta")),
    ("Cmd+ArrowLeft", 37, "ArrowLeft", "ArrowLeft", "", 8, "moveToLeftEndOfLine", "moveToLeftEndOfLine", "ta", (KEYS_VALUE, 0, 0, "ta")),
    ("Cmd+ArrowRight", 39, "ArrowRight", "ArrowRight", "", 8, "moveToRightEndOfLine", "moveToRightEndOfLine", "ta", (KEYS_VALUE, 11, 11, "ta")),
    ("Cmd+ArrowUp", 38, "ArrowUp", "ArrowUp", "", 8, "moveToBeginningOfDocument", "moveToBeginningOfDocument", "ta", (KEYS_VALUE, 0, 0, "ta")),
    ("Cmd+ArrowDown", 40, "ArrowDown", "ArrowDown", "", 8, "moveToEndOfDocument", "moveToEndOfDocument", "ta", (KEYS_VALUE, 23, 23, "ta")),
    ("Shift+Cmd+ArrowLeft", 37, "ArrowLeft", "ArrowLeft", "", 9, "moveToLeftEndOfLineAndModifySelection",
     "moveToLeftEndOfLineAndModifySelection", "ta", (KEYS_VALUE, 0, 6, "ta")),
    ("Shift+ArrowRight", 39, "ArrowRight", "ArrowRight", "", 1, "moveRightAndModifySelection", "moveRightAndModifySelection", "ta", (KEYS_VALUE, 6, 7, "ta")),
    ("Shift+ArrowLeft", 37, "ArrowLeft", "ArrowLeft", "", 1, "moveLeftAndModifySelection", "moveLeftAndModifySelection", "ta", (KEYS_VALUE, 5, 6, "ta")),
    ("Option+Backspace", 8, "Backspace", "Backspace", "", 4, "deleteWordBackward", "deleteWordBackward", "ta", ("world\nsecond line", 0, 0, "ta")),
    ("Option+Delete", 46, "Delete", "Delete", "", 4, "deleteWordForward", "deleteWordForward", "ta", ("hello \nsecond line", 6, 6, "ta")),
    ("Cmd+Backspace", 8, "Backspace", "Backspace", "", 8, "deleteToBeginningOfLine", "deleteToBeginningOfLine", "ta", ("world\nsecond line", 0, 0, "ta")),
    ("Return (textarea)", 13, "Enter", "Enter", "\r", 0, "insertNewline", "", "ta", ("hello \nworld\nsecond line", 7, 7, "ta")),
    ("Tab (textarea)", 9, "Tab", "Tab", "", 0, "insertTab", "", "ta", ("", 0, 0, "after")),
    ("Shift+Tab (input)", 9, "Tab", "Tab", "", 1, "insertBacktab", "", "after", (None, None, None, "ta")),
]

def remote_keys():
    m_rk = mark()
    req("tab.create", id="rk", url=ORIGIN + "/index.html?remote&keys", w=800, h=600)
    check(wait_event(ev("loading", "rk", loading="false"), m_rk, timeout=15) is not None, "remote keys page loaded")
    time.sleep(0.3)
    def rk(**a): return req("remoteinput", "rk", **a)
    def evaluate(**p):  # Runtime.evaluate is rate limited per tab (20 burst, 10/s): wait out a refusal
        for _ in range(20):
            r, m = cdp("rk", "Runtime.evaluate", **p)
            if not (m and "error" in m): return r, m
            time.sleep(0.15)
        return r, m
    def focus(field):
        y = "0.25" if field == "ta" else "0.392"  # #ta CSS 100...200, #after 220...250 of 600
        for ph in ("down", "up"): rk(type="mouse", phase=ph, button="left", x="0.6", y=y, clicks=1, mods=0)
        evaluate(expression="(()=>{for(const id of ['ta','after'])document.getElementById(id).value='';"
                 "const f=document.getElementById(%s);f.value=%s;f.setSelectionRange(6,6);})()"
                 % (json.dumps(field), json.dumps(KEYS_VALUE)))
    def state():
        _, m = evaluate(returnByValue=True, expression=
                   "(()=>{const a=document.activeElement;const f=a&&a.value!==undefined?a:document.getElementById('ta');"
                   "return JSON.stringify([f.value,f.selectionStart,f.selectionEnd,a?a.id:'']);})()")
        try: return tuple(json.loads(m["result"]["result"]["value"]))
        except Exception: return ("?", m)
    def via_remote(row, cmd):
        name, vk, code, key, text, mods, _, _, field, _ = row
        focus(field)
        rs = [rk(type="key", phase=ph, vk=vk, code=code, key=key, text=text if ph == "down" else "", mods=mods,
                 commands=cmd if ph == "down" else "") for ph in ("down", "up")]
        time.sleep(0.05)
        return state(), all(r and r["ok"] for r in rs), rs
    def via_cdp(row):
        name, vk, code, key, text, mods, selector, _, field, _ = row
        focus(field)
        cdpm = ((mods & 1) and 8) | ((mods & 2) and 2) | ((mods & 4) and 1) | ((mods & 8) and 4)
        for ph in ("down", "up"):
            p = dict(type=("keyDown" if text else "rawKeyDown") if ph == "down" else "keyUp", windowsVirtualKeyCode=vk,
                     code=code, key=key, modifiers=cdpm)
            if text and ph == "down": p["text"] = text
            if ph == "down": p["commands"] = [selector]
            cdp("rk", "Input.dispatchKeyEvent", **p)
        time.sleep(0.05)
        return state()
    def matches(got, want): return len(got) == 4 and all(w is None or g == w for g, w in zip(got, want))
    print("MEASURED remote editing keys (start %r caret 6): name | bare remoteinput | cdp + AppKit selector | remoteinput + sent command" % KEYS_VALUE)
    for row in KEY_ROWS:
        bare, _, _ = via_remote(row, "")
        with_cdp = via_cdp(row)
        fixed, ok, rs = via_remote(row, row[7])
        print("MEASURED key %-20s sel %-38s bare %-8s cdp %-8s sent %-38s %s %r%s" % (
            row[0], row[6], "edits" if matches(bare, row[9]) else "NOTHING" if bare[:3] == (KEYS_VALUE, 6, 6) else "other",
            "edits" if matches(with_cdp, row[9]) else "other", row[7] or "-", "ok" if matches(fixed, row[9]) else "FAIL", fixed,
            "" if ok else " REFUSED %s" % [r for r in rs if not (r and r["ok"])][:1]))
        check(ok and matches(fixed, row[9]), "remote %s (+ %r) -> %r (%r)" % (row[0], row[7], row[9], fixed))
    # Refused even for a key: clipboard, insertion, a duplicate, more than 8.
    st_a = req("stats")["result"]
    bad = ["paste", "insertTab", "moveLeft,moveLeft", "moveLeft:", "MoveLeft", ",".join(["moveLeft", "moveRight", "moveUp", "moveDown",
           "deleteBackward", "deleteForward", "selectAll", "undo", "redo"])]
    for cmd in bad:
        r = rk(type="key", phase="down", vk=37, code="ArrowLeft", key="ArrowLeft", text="", mods=8, commands=cmd)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "remoteinput commands %r -> invalidRequest %s" % (cmd, r))
    st_b = req("stats")["result"]
    check(int(st_b["input_refused"]) - int(st_a["input_refused"]) == len(bad), "refused commands counted in input_refused")
    req("tab.destroy", "rk")

def windows():
    return int(subprocess.run([TOOL, "windows", str(p.pid)], capture_output=True, text=True).stdout.strip() or -1)

# Media (#317) helpers. PBH_MEDIA_STRESS=N: only ready + t1, then N rounds of the screencast op + media block, then
# SIGTERM (reproduction loop for a first record that never came, review of Task 3); the host gets PBH_STALL_SAMPLE
# (its main-thread watchdog samples itself into the run dir at each stall).
DISMISS_LOOP = int(os.environ.get("PBH_DISMISS_LOOP", "0") or 0)  # N rounds of the native dismiss block on fresh origins, nothing else
MEDIA_STRESS = int(os.environ.get("PBH_MEDIA_STRESS", "0") or 0)
class StressDone(Exception): pass

def host_log_tail(n=25):
    try: return open(errp).read().splitlines()[-n:]
    except Exception as e: return [repr(e)]

def media_diag(what):
    # A media wait failed: is the main thread alive (hello/stats on short timeouts), and keep its stack (sample).
    t = time.time(); h = req("hello", timeout=2); th = time.time() - t
    t = time.time(); st = req("stats", timeout=2); ts = time.time() - t
    out = os.path.join(base, "sample-%d.txt" % int(time.time() * 1000))
    smp = subprocess.Popen(["/usr/bin/sample", str(p.pid), "3", "-file", out], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    print("DIAG %s: hello %s in %.2fs, stats %s in %.2fs, sample -> %s" % (what, h and h.get("ok"), th, st and st.get("result"), ts, out))
    try: smp.wait(10)
    except Exception: pass
    for l in host_log_tail(): print("DIAG log:", l)

def media_sessions_settle(want, timeout=1.5):
    end = time.time() + timeout
    while True:
        got = req("stats")["result"].get("media_sessions")
        if got == want or time.time() > end: return got == want
        time.sleep(0.05)

class Media:
    """One media connection (auth, then `media`) and its binary records."""
    def __init__(self):
        self.mc = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); self.mc.connect(sock); self.mc.settimeout(10)
        self.mc.sendall((json.dumps({"id": 1, "op": "auth", "args": {"token": TOKEN}}) + "\n").encode())
        self.mc.sendall((json.dumps({"id": 2, "op": "media"}) + "\n").encode())
        buf = b""
        while buf.count(b"\n") < 2: buf += self.mc.recv(4096)
        lines = buf.split(b"\n")
        self.auth, self.ready, self.buf = json.loads(lines[0]), json.loads(lines[1]), b"\n".join(lines[2:])
        self.recs = []
    def ok(self): return self.auth.get("ok") is True and self.ready.get("result", {}).get("media") == "ready"
    def recv(self, pred, timeout=8, diag=None):
        end = time.time() + timeout
        while True:
            for r in self.recs:
                if pred(r): self.recs.remove(r); return r
            if time.time() > end:
                if diag: media_diag(diag)
                return None
            self.mc.settimeout(max(0.05, end - time.time()))
            try: d = self.mc.recv(1 << 20)
            except socket.timeout: d = None
            if d == b"": return None
            if d: self.buf += d
            b = self.buf
            while len(b) >= 4 and len(b) >= 4 + int.from_bytes(b[:4], "big"):
                n = int.from_bytes(b[:4], "big"); body = b[4:4 + n]; b = b[4 + n:]
                sl = body[0]; sid = body[1:1 + sl].decode(); o = 1 + sl
                flags = body[o]; w = int.from_bytes(body[o + 9:o + 11], "big"); h = int.from_bytes(body[o + 11:o + 13], "big")
                ltr = int.from_bytes(body[o + 13:o + 21], "big"); o += 21 + (8 if flags & 8 else 0)
                content = None
                if flags & 0x10: content = int.from_bytes(body[o:o + 4], "big"); o += 4
                self.recs.append({"sid": sid, "flags": flags, "content": content, "w": w, "h": h, "ltr": ltr, "payload": body[o:], "at": time.time()})
            self.buf = b
    def ctl(self, op, **args):
        self.mc.sendall((json.dumps({"id": 0, "op": op, "args": {k: str(v) for k, v in args.items()}}) + "\n").encode())
    def close(self): self.mc.close()

# Inspector (#415). PBH_INSPECTOR=1: only ready + t1 + this block. Frontend attached and fed (stats: inspector_connected,
# inspector_domains DOM = Elements tree loaded, Network after a person reload), agent cdp on the same tab keeps working
# and sees no inspector-only domain, surface addressing (ops, events, media), wrong / unknown bridge paths closed
# without a byte, close / reopen / tab destroy release the surface. Renderer crash: see the crash block.
INSPECTOR_ONLY = os.environ.get("PBH_INSPECTOR") == "1"
INSPECTOR_ONLY_DOMAINS = ("Network.", "Debugger.", "CSS.", "Overlay.", "Runtime.", "Target.", "Profiler.", "Animation.",
                          "Inspector.", "Audits.", "ServiceWorker.", "Storage.", "Security.", "LayerTree.", "Preload.")

def nstats(): return req("stats")["result"]

def domains():
    out = {}
    for kv in nstats().get("inspector_domains", "").split(","):
        if ":" in kv: k, v = kv.split(":"); out[k] = int(v)
    return out

def pace(seconds):
    # Spacing of synthetic input events: a busy wait, because macOS coalesces timers of a background process
    # (measured #1326: time.sleep(0.016) took 63 ms, a fling that slow barely bounces).
    end = time.monotonic() + seconds
    while time.monotonic() < end: pass

def poll(cond, timeout=20, step=0.1):
    end = time.time() + timeout
    while time.time() < end:
        if cond(): return True
        time.sleep(step)
    return cond()

def bridge_port():
    r = subprocess.run(["lsof", "-a", "-p", str(p.pid), "-iTCP", "-sTCP:LISTEN", "-P", "-n", "-Fn"], capture_output=True, text=True)
    ports = [int(l.rsplit(":", 1)[1]) for l in r.stdout.splitlines() if l.startswith("n127.0.0.1:")]
    return ports[0] if len(ports) == 1 else None

def ws_refused(port, path):
    c = socket.create_connection(("127.0.0.1", port), timeout=5)
    c.sendall(("GET %s HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
               "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n\r\n" % (path, port)).encode())
    try: got = c.recv(4096)
    except Exception as e: got = repr(e).encode()
    c.close()
    return got == b""

# Page notes (#1643, page_element.h): `element` and `capture` on tests/page/notes.html (800 x 600, every box placed by hand).
# PBH_NOTES=1: only ready + t1 + this block. Tab nt = person, never driven by cdp; tab nh = its page is driven by cdp.
NOTES_ONLY = os.environ.get("PBH_NOTES") == "1"
def notes_block():
    other = "http://localhost:%d" % PORT
    def load(tab, query, **a):
        m = mark()
        req("tab.create", id=tab, url=ORIGIN + "/notes.html?" + query, w=800, h=600, **a)
        check(wait_event(ev("loading", tab, loading="false"), m, timeout=15) is not None, "notes page loaded in %s" % tab)
        time.sleep(0.5)
    def el(tab="nt", **a):
        r = req("element", tab, **a)
        return r["result"] if r and r.get("ok") else {"error": r}
    def at(x, y, tab="nt", **a): return el(tab, x=x / 800, y=y / 600, **a)
    def near(r, x, y, w, h, tol=1.5):
        try: got = (float(r["x"]) * 800, float(r["y"]) * 600, float(r["w"]) * 800, float(r["h"]) * 600)
        except Exception: return False
        return all(abs(g - e) <= tol for g, e in zip(got, (x, y, w, h)))
    m_nt = mark()
    load("nt", "other=" + other)
    r = at(60, 30)
    check(r.get("found") == "1" and r["tag"] == "button" and r["role"] == "button" and r["selector"] == '["#save"]' and r["text"] == "Save it"
          and r["label"] == "Save the page" and near(r, 20, 20, 100, 30) and r["shown"] == "1" and r["frame"] == "0" and r["field"] == "", "element at a button %s" % r)
    check(r.get("vw") == "800" and r.get("vh") == "600" and r.get("sx") == "0" and r.get("sy") == "0"
          and r.get("url", "").startswith(ORIGIN + "/notes.html"), "element answers the page and view")
    check("onclick" not in r.get("html", "x onclick") and "data-secret" not in r["html"] and '<button id="save"' in r["html"], "html keeps named attributes only %s" % r.get("html"))
    styles = json.loads(r.get("styles", "[]"))
    check("background-color: rgb(1, 2, 3)" in styles and not any(s.startswith(("opacity", "float")) for s in styles), "non-default styles %s" % styles)
    # Shadow roots (nested), slots.
    r = at(40, 80)
    check(r.get("text") == "Deep" and len(json.loads(r["selector"])) == 3 and near(r, 20, 70, 100, 30), "element in nested shadow roots %s" % r)
    again = el(selector=r.get("selector", ""))
    check(again.get("text") == "Deep" and again.get("selector") == r.get("selector"), "found again by selector through shadow roots %s" % again)
    r = at(200, 80)
    p = el(selector=r.get("selector", ""), move="parent")
    check(r.get("text") == "Slotted" and p.get("tag") == "section", "parent of a slotted element is the box around its slot %s" % p)
    # A same-origin frame (border 5, padding 3), another site's frame, a scaled and a rotated one.
    r = at(50, 160)
    check(r.get("text") == "Framed" and len(json.loads(r["selector"])) == 2 and near(r, 38, 138, 80, 30) and r["frame"] == "0", "element in a same-origin frame %s" % r)
    again = el(selector=r.get("selector", ""))
    check(again.get("text") == "Framed" and near(again, 38, 138, 80, 30), "found again by selector in a frame %s" % again)
    r = at(300, 160)
    check(r.get("tag") == "iframe" and r["frame"] == "1" and r["text"] == "" and near(r, 250, 130, 200, 60), "another site's frame is one element %s" % r)
    r = at(505, 142)
    check(r.get("text") == "Framed" and near(r, 495, 135, 40, 15), "element in a scaled frame %s" % r)
    r = at(700, 160)
    check(r.get("tag") == "iframe" and r["frame"] == "0", "a rotated frame is one element %s" % r)
    # Parent and child.
    r = el(selector='["#leaf"]', move="parent")
    check(r.get("selector") == '["#branch"]', "parent %s" % r)
    r = el(selector='["#branch"]', move="child")
    check(r.get("text") == "First", "child without a point is the first one shown %s" % r)
    r = el(selector='["#branch"]', move="child", x=170 / 800, y=230 / 600)
    check(r.get("selector") == '["#leaf"]', "child under the point %s" % r)
    r = el(selector='["html"]', move="parent")
    check(r.get("found") == "0" and "text" not in r, "no parent above the page %s" % r)
    r = el(selector='["#gone"]')
    check(r.get("found") == "0", "a selector that matches nothing %s" % r)
    r = el(selector='["##"]')
    check(r.get("found") == "0", "a selector that is no selector %s" % r)
    # Fields: values never leave the page, for the field, what is inside it, or anything around it.
    for x, tag, state, label in ((60, "input", "filled", "Your name"), (180, "input", "password", "Pass phrase"), (300, "textarea", "filled", ""),
                                 (420, "select", "filled", ""), (510, "div", "filled", ""), (660, "input", "empty", "Nothing yet")):
        r = at(x, 280)
        check(r.get("tag") == tag and r["field"] == state and r["text"] == "" and r["label"] == label and "SECRET" not in json.dumps(r), "%s field %s" % (state, r))
        if state == "password": check(r.get("html") == "" and r["styles"] == "[]", "a password field gives its name only %s" % r)
    k = el(selector='["#edit > b"]')
    check(k.get("field") == "filled" and k["text"] == "" and "SECRET" not in json.dumps(k), "inside an editable box %s" % k)
    r = el(selector='["#fields"]')
    check(r.get("found") == "1" and "SECRET" not in json.dumps(r) and "input" in r.get("html", ""), "around fields no value %s" % r)
    r = el(selector='["#revealed"]')
    check(r.get("field") == "password" and "SECRET" not in json.dumps(r), "a revealed password is still a password %s" % r)
    r = el(selector='["#nested"]')
    check(r.get("field") == "password" and r["html"] == "" and "SECRET" not in json.dumps(r), "a password field in an editable box %s" % r)
    r = el(selector='["#draft"]')
    check(r.get("field") == "filled" and r["label"] == "" and "SECRET" not in json.dumps(r), "a link in a draft gives none of its attributes %s" % r)
    # A page that hides DOM properties behind form controls and patches built-ins.
    r = at(60, 330)
    check(r.get("tag") == "form" and r["selector"] == '["#trap"]' and near(r, 20, 315, 200, 40), "a form with controls named like DOM properties %s" % r)
    r = el(selector='["#trap"]', move="parent")
    check(r.get("tag") == "body", "and its parent %s" % r)
    r = at(260, 330)
    check(r.get("text") == "one two three" and "\n" not in r["text"], "text is one line %s" % r)
    # Scrolled and off the view.
    r = el(selector='["#far"]')
    check(r.get("found") == "1" and r["shown"] == "0" and near(r, 20, 1500, 100, 30), "an element below the view %s" % r)
    r = el(selector='["#edge"]')
    check(r.get("found") == "1" and r["shown"] == "0", "an element that starts where the view ends is not shown %s" % r)
    r = el(x=1, y=1)
    check(r.get("selector") == '["#corner"]', "the far corner still has an element %s" % r)
    # Hover: pipelined lookups, only the newest is answered.
    got = {}
    def one(i): got[i] = req("element", "nt", x=0.075, y=0.05, hover="true")
    ts = [threading.Thread(target=one, args=(i,)) for i in range(20)]
    for t in ts: t.start()
    for t in ts: t.join()
    codes = [(g or {}).get("code", "ok") if not (g or {}).get("ok") else "ok" for g in got.values()]
    check(len(codes) == 20 and set(codes) <= {"ok", "superseded"} and codes.count("ok") >= 1, "hover lookups answered or superseded %s" % codes)
    r = req("element", "nt", x=0.075, y=0.05, hover="true")
    check(r and r["ok"] and r["result"]["selector"] == '["#save"]', "a hover lookup alone is answered")
    # Capture.
    r = req("capture", "nt")
    img = Image.open(io.BytesIO(base64.b64decode(r["result"]["data"]))) if r and r.get("ok") else None
    scale = img.size[0] / 800 if img else 0
    check(img is not None and r["result"]["type"] == "image/png" and scale in (1, 2) and img.size[1] == 600 * scale
          and img.convert("RGB").getpixel((int(24 * scale), int(24 * scale)))[2] < 60, "capture is the view %s" % (img and img.size,))
    # Refusals.
    for op, bad in (("element", {}), ("element", {"x": "2", "y": "0"}), ("element", {"selector": "#save"}), ("capture", {"x": "1"})):
        r = req(op, "nt", **bad)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "%s %s -> invalidRequest" % (op, bad))
    for op in ("element", "capture"):
        r = req(op, "nope")
        check(r and r.get("code") == "unknownTab", "%s on an unknown tab" % op)
        r = req(op, "nt#inspector")
        check(r and r.get("code") == "unknownTab", "%s on a surface that is not open" % op)
    # Reload: found again; the tab is still the person's (a loopback reload loads, no cdp event was ever sent).
    m = mark()
    r = req("reload", "nt")
    check(wait_event(ev("loading", "nt", loading="false"), m, timeout=10) is not None and wait_event(ev("nav.blocked", "nt"), m, timeout=0.5) is None
          and not any(e["event"] == "cdp" and e.get("tab") == "nt" for e in allev[m_nt:]), "lookups and captures leave the tab the person's")
    r = el(selector='["#save"]')
    check(r.get("text") == "Save it", "found again after a reload %s" % r)

    # A page driven by cdp: scroll, zoom, a hung page, navigation and close during a lookup.
    load("nh", "other=" + other)
    def js(expr): return cdp("nh", "Runtime.evaluate", expression=expr, returnByValue=True)
    r, m = js("typeof elementFromPoint + (window.touched || '')")
    js("scrollTo(0, 1400)")
    time.sleep(0.2)
    r = at(60, 115, tab="nh")
    check(r.get("selector") == '["#far"]' and r["sy"] == "1400" and near(r, 20, 100, 100, 30), "element on a scrolled page %s" % r)
    js("scrollTo(0, 0)")
    req("zoom", "nh", level=3)
    time.sleep(0.5)
    f = 1.2 ** 3
    r = at(60 * f, 30 * f, tab="nh")
    check(r.get("selector") == '["#save"]' and near(r, 20 * f, 20 * f, 100 * f, 30 * f, 3), "element on a zoomed page %s" % r)
    r = at(50 * f, 160 * f, tab="nh")
    check(r.get("text") == "Framed" and near(r, 38 * f, 138 * f, 80 * f, 30 * f, 3), "element in a frame on a zoomed page %s" % r)
    req("zoom", "nh", level=0)
    seen = js("document.documentElement.outerHTML.includes('percolator') || Object.keys(window).some((k) => /percolator/i.test(k))")[1]
    check(seen and seen["result"]["result"].get("value") is False, "nothing is left in the page")
    m_c = mark()
    at(60, 30, tab="nh")
    time.sleep(0.2)
    check(not any(e["event"] == "cdp" and e.get("tab") == "nh" and "percolator" in json.dumps(e) for e in allev[m_c:]), "the agent sees no lookup event")
    # Deep in a page without ids, with long class lists: twice the same 25 levels.
    js("""(() => { for (const side of [0, 1]) { const box = document.createElement('div');
           box.style.cssText = 'position:fixed;top:400px;width:60px;height:20px;left:' + (400 + side * 100) + 'px'; let at = box;
           for (let i = 0; i < 25; i++) { const a = document.createElement('div'), b = document.createElement('div');
             for (const c of [a, b]) c.className = 'flex items-center justify-between'; at.append(a, b); at = b; }
           at.textContent = 'Side' + side; document.body.append(box); } })()""")
    r = at(505, 408, tab="nh")
    again = el(tab="nh", selector=r.get("selector", "[]"))
    check(r.get("text") == "Side1" and again.get("text") == "Side1", "a deep element without ids is found again %s %s" % (r, again))
    m_a = mark()  # driven by cdp = agent rules: another private host is still refused after a lookup and a capture
    req("capture", "nh")
    js("location.href = 'http://a.localhost:%d/index.html'" % PORT)
    e = wait_event(ev("nav.blocked", "nh"), m_a, timeout=5)
    check(e is not None and e["data"]["reason"] == "local-network", "lookups and captures leave an agent's tab under agent rules %s" % (e and e["data"]))
    js("for (let i = 0; i < 20000; i++) document.body.append(Object.assign(document.createElement('p'), {textContent: i}))")
    took = []
    for _ in range(15):
        t_l = time.time(); at(60, 30, tab="nh", hover="true"); took.append(time.time() - t_l)
    whole = time.time(); r = el(tab="nh", selector='["body"]'); whole = time.time() - whole
    check(r.get("tag") == "body", "the body of a page of 20000 elements %s" % str(r)[:200])
    print("MEASURED lookup on 20000 elements: median %.1f ms, body %.1f ms" % (sorted(took)[7] * 1000, whole * 1000))
    js("setTimeout(() => { const t = Date.now(); while (Date.now() - t < 4000); }, 50)")
    time.sleep(0.2)
    t_h = time.time()
    r = req("element", "nh", x=0.1, y=0.1)
    check(r and r.get("code") == "invalidRequest" and 1.5 < time.time() - t_h < 3.5, "a hung page fails the lookup in 2 s (%.1f) %s" % (time.time() - t_h, r))
    time.sleep(3)
    r = at(60, 30, tab="nh", hover="true")
    check(r.get("selector") == '["#save"]', "lookups work once the page is back %s" % r)
    # Pinch zoom: the view is the part on screen, for the point, the rectangle and the scroll position.
    load("np", "other=" + other)
    req("input", "np", type="focus", on="true")
    def pinch(phase, mag): return req("input", "np", type="magnify", phase=phase, x=100, y=500, magnification=mag)
    pinch("begin", 0)
    for _ in range(12): pinch("change", 0.06); time.sleep(0.016)
    pinch("end", 0); time.sleep(0.6)
    r = el(tab="np", selector='["#fields"]')
    c, m = cdp("np", "Runtime.evaluate", returnByValue=True, expression="[visualViewport.scale, visualViewport.pageLeft, visualViewport.pageTop]")
    scale, left, top = m["result"]["result"]["value"]
    check(scale > 1.2 and top > 5 and near(r, (20 - left) * scale, (265 - top) * scale, 720 * scale, 30 * scale, 3)
          and abs(float(r["sy"]) - top) < 1 and abs(float(r["sx"]) - left) < 1 and abs(float(r["vw"]) - 800 / scale) < 1, "a pinch-zoomed view (%s, %s, %s) %s" % (scale, left, top, r))
    r = at((70 - left) * scale, (280 - top) * scale, tab="np")
    check(r.get("selector") == '["#name"]', "a point of a pinch-zoomed view %s" % r)
    req("tab.destroy", "np")
    out = {}
    def during(k, op): out[k] = req(op, "nh", timeout=15, **({} if op == "capture" else {"x": "0.1", "y": "0.1", **({"hover": "true"} if k % 2 else {})}))
    def burst(first): return [threading.Thread(target=during, args=(first + k, "capture" if k == 5 else "element")) for k in range(6)]
    ts = burst(0)
    for t in ts: t.start()
    req("nav", "nh", url=ORIGIN + "/index.html", origin="person")
    for t in ts: t.join()
    ts = burst(10)
    for t in ts: t.start()
    req("tab.destroy", "nh")
    for t in ts: t.join()
    check(len(out) == 12 and all(v is not None for v in out.values()), "every lookup is answered through a navigation and a close %s" % {k: v and v.get("code", "ok") for k, v in out.items()})
    req("tab.destroy", "nt")

# Percolator's section (#1707, section_click.h, helpers/issue-section) on the saved GitHub pages: whose clicks count.
# PBH_SECTION=1: only ready + t1 + this block. `cdp` here reads where things are; only its Input.* are an agent's input.
SECTION_ONLY = os.environ.get("PBH_SECTION") == "1"
def section_block():
    W, H = 1000, 700
    page = ORIGIN + "/acme/widgets/issues/42"
    names = [100]
    def js(expr, **a):
        r, m = cdp("se", "Runtime.evaluate", expression=expr, returnByValue=True, **a)
        return m["result"]["result"].get("value") if m and "result" in m else m
    def state(session=None): return json.dumps({"issue": "acme/widgets#42", **({"session": session} if session else {})})
    def show(session=None, url=page): return req("section", "se", url=url, state=state(session))
    def shown(role="region"):
        return js("JSON.stringify([...document.querySelectorAll('[role=%s][aria-label=Percolator]')].filter(e => e.checkVisibility()).map(e => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height]; }))" % role)
    def until(want, what, role="region"):
        end = time.time() + 6
        while time.time() < end and len(json.loads(shown(role) or "[]")) != want: time.sleep(0.2)  # evaluate is rate limited
        boxes = json.loads(shown(role) or "[]")
        check(len(boxes) == want, "section: %s (%s)" % (what, boxes)); return boxes
    def button():  # the section's last row, above its padding (section.js)
        x, y, w, h = until(1, "drawn once")[0]
        return x + w / 2, y + h - 31
    def name(): names[0] += 1; return str(names[0])
    def local(x, y, by=True):
        n = name()
        for p in ("down", "up"): req("input", "se", type="mouse", phase=p, button="left", x=x, y=y, clicks=1, **({"by": n} if by else {}))
        return n
    def remote(x, y):
        n = name()
        for p in ("down", "up"): req("remoteinput", "se", type="mouse", phase=p, button="left", x=x / W, y=y / H, clicks=1, mods=0, by=n)
        return n
    def key(vk, code, k, text=""):
        n = name()
        for p in ("down", "up"): req("remoteinput", "se", type="key", phase=p, vk=vk, code=code, key=k, text=text if p == "down" else "", mods=0, commands="", by=n)
        return n
    def agent(x, y):
        for t in ("mousePressed", "mouseReleased"): cdp("se", "Input.dispatchMouseEvent", type=t, x=x, y=y, button="left", clickCount=1)
    def clicked(since, by, what, action="start"):
        e = wait_event(ev("section.click", "se"), since, timeout=3)
        check(e is not None and e["data"] == {"by": by, "action": action, "issue": "acme/widgets#42"}, "section: %s %s" % (what, e and e["data"]))
    def silent(since, what):
        time.sleep(0.5)
        with cv: got = [e["data"] for e in allev[since:] if e["event"] == "section.click"]
        check(not got, "section: %s does nothing %s" % (what, got))

    m = mark()
    req("tab.create", id="se", url=page, w=W, h=H)
    check(wait_event(ev("loading", "se", loading="false"), m, timeout=15) is not None, "section: page loaded")
    for bad in ({"url": page}, {"url": page, "state": ""}, {"url": page, "state": "x"}, {"url": page, "state": json.dumps("a" * 5000)}):
        r = req("section", "se", **bad); check(r and r.get("code") == "invalidRequest", "section: malformed op refused %s" % str(bad)[:60])
    r = show(url=ORIGIN + "/other"); time.sleep(0.4)
    check(r["ok"] and shown() == "[]", "section: another address's section is not added")
    check(js("typeof percolatorSection + typeof percolatorSectionClick") == "undefinedundefined", "section: the page's world has none of it")
    show()
    bx, by_ = button()
    m = mark(); n = local(bx, by_); clicked(m, n, "a local person's click")
    m = mark(); n = remote(bx, by_); clicked(m, n, "a remote person's click")
    m = mark(); local(bx, by_, by=False); silent(m, "an unnamed input")
    m = mark(); agent(bx, by_); silent(m, "an agent's click")
    m = mark(); local(20, 600); agent(bx, by_); silent(m, "an agent's click right after a person's elsewhere")
    m = mark(); js("document.querySelectorAll('[aria-label=Percolator]').forEach(e => { e.click(); e.dispatchEvent(new MouseEvent('click', {bubbles: true, composed: true})); })", userGesture=True)
    silent(m, "the page's own click()")
    # Another world by its number: refused before the page (step 1), for every small number.
    m = mark(); codes = set()
    for i in range(1, 7):
        for method, p in (("Runtime.evaluate", {"expression": "percolatorSectionClick('{}')", "contextId": i}), ("DOM.resolveNode", {"nodeId": 1, "executionContextId": i})):
            _, a = cdp("se", method, **p); codes.add(a and a.get("error", {}).get("code"))
    check(codes == {-32602}, "section: an agent can't name its world %s" % codes); silent(m, "trying")
    # Keys: the person's focus counts, the agent's doesn't.
    show({"name": "Reorder rows", "status": "Working"}); time.sleep(0.2)
    bx, by_ = button()
    m = mark(); n = local(bx, by_); clicked(m, n, "Show Session", "show")
    m = mark(); n = key(13, "Enter", "Enter", "\r"); clicked(m, n, "Return on the button the person focused", "show")
    m = mark(); n = key(32, "Space", " ", " "); clicked(m, n, "Space", "show")
    cdp("se", "Input.dispatchKeyEvent", type="keyDown", key="Shift", code="ShiftLeft", windowsVirtualKeyCode=16)
    m = mark(); key(13, "Enter", "Enter", "\r"); key(13, "Enter", "Enter", "\r"); silent(m, "Return after an agent's input")
    # Zoomed pages, and a pinched one.
    req("zoom", "se", level="1.5"); time.sleep(0.5)
    factor = 1.2 ** 1.5
    zx, zy = button()
    m = mark(); n = local(zx * factor, zy * factor); clicked(m, n, "a click on a zoomed page", "show")
    m = mark(); n = remote(zx * factor, zy * factor); clicked(m, n, "a remote click on a zoomed page", "show")
    req("zoom", "se", level="0"); time.sleep(0.5)
    req("input", "se", type="focus", on="true")
    def pinch(phase, mag): req("input", "se", type="magnify", phase=phase, x=bx, y=by_, magnification=mag)
    pinch("begin", 0)
    for _ in range(16): pinch("change", 0.06); time.sleep(0.016)
    pinch("end", 0); time.sleep(0.6)
    scale, left, top = js("[visualViewport.scale, visualViewport.offsetLeft, visualViewport.offsetTop]")
    bx, by_ = button()
    m = mark(); n = local((bx - left) * scale, (by_ - top) * scale); check(scale > 1.2, "section: pinched %s" % scale); clicked(m, n, "a click on a pinched page", "show")
    # Reload: back with the state the daemon last gave, without a word from it. Then the inspector's end, then off.
    m = mark(); req("reload", "se", origin="person")
    check(wait_event(ev("loading", "se", loading="false"), m, timeout=15) is not None, "section: reloaded")
    def at(x, y):  # a point of the page in the view, which a pinch scales and moves
        scale, left, top = js("[visualViewport.scale, visualViewport.offsetLeft, visualViewport.offsetTop]")
        return (x - left) * scale, (y - top) * scale
    until(1, "back after a reload"); time.sleep(0.7)  # Chromium drops input until a new page has painted
    m = mark(); n = local(*at(*button())); clicked(m, n, "a click after a reload", "show")
    req("inspector.open", "se"); time.sleep(1.5); req("inspector.close", "se"); time.sleep(0.5)
    m = mark(); n = local(*at(*button())); clicked(m, n, "a click after an inspector closed", "show")
    pinch("begin", 0)  # back to the whole page, or the icon is outside the view
    for _ in range(20): pinch("change", -0.06); time.sleep(0.016)
    pinch("end", 0); time.sleep(0.6)
    req("geometry", "se", w=600, h=H)
    icon = until(2, "an icon in each header while the sidebar is below", role="group")
    if icon:
        x, y, w, h = icon[0]
        m = mark(); n = local(*at(x + w / 2, y + h / 2)); clicked(m, n, "the icon", "show")
    req("section", "se", url="", state=""); until(0, "turned off")
    m = mark(); local(bx, by_); silent(m, "a click where it was")
    check(not any(e["event"] == "cdp" and "bindingCalled" in e["data"].get("m", "") for e in allev), "section: an agent never hears of its clicks")
    req("tab.destroy", "se")

# Sleep (#1666, page_history.h, page_sleep.h): a tab made again with saved history walks it both ways as one list, a new link
# drops the saved forward entries, a refused saved address moves nothing; `sleep.check` on tests/page/sleep.html (typed and
# untouched fields, rich text, playing and muted sound, form result, loading page); `capture` as JPEG.
# PBH_SLEEP=1: only ready + t1 + this block.
SLEEP_ONLY = os.environ.get("PBH_SLEEP") == "1"
def sleep_block():
    page = lambda n: ORIGIN + "/sleep.html?" + n
    def last(name, tab):
        with cv: es = [e["data"] for e in allev if e["event"] == name and e.get("tab") == tab]
        return es[-1] if es else {}
    def state(tab):
        h, l = last("history", tab), last("loading", tab)
        names = lambda j: "".join(u.split("?")[-1] for u in json.loads(j)[::2])
        return names(h.get("back", "[]")), last("url", tab).get("url", "").split("?")[-1], names(h.get("forward", "[]")), l.get("back"), l.get("forward"), l.get("loading")
    def settles(tab, want, what):
        end = time.time() + 8
        while time.time() < end and state(tab) != want: time.sleep(0.05)
        time.sleep(0.4)
        check(state(tab) == want, "%s: %s, want %s" % (what, state(tab), want))
    saved = lambda names: json.dumps([x for n in names for x in (page(n), n)])
    req("tab.create", id="sl", url=page("c"), w=800, h=600, back=saved("ab"), forward=saved("de"))
    settles("sl", ("ab", "c", "de", "true", "true", "false"), "sleep: made again with its history")
    req("back", "sl", origin="person"); settles("sl", ("a", "b", "cde", "true", "true", "false"), "sleep: saved back")
    req("back", "sl", origin="person"); settles("sl", ("", "a", "bcde", "false", "true", "false"), "sleep: saved back to the first")
    req("back", "sl", origin="person"); settles("sl", ("", "a", "bcde", "false", "true", "false"), "sleep: nothing before the first")
    for i, w in enumerate((("a", "b", "cde"), ("ab", "c", "de"), ("abc", "d", "e"))):
        req("forward", "sl", origin="person"); settles("sl", w + ("true", "true", "false"), "sleep: saved forward %d" % i)
    cdp("sl", "Runtime.evaluate", expression="1")
    time.sleep(1.2)
    check(last("history", "sl").get("origin") == "agent", "sleep: an agent's call puts the saved tab under its rules")
    req("nav", "sl", url=page("x")); settles("sl", ("abcd", "x", "", "true", "false", "false"), "sleep: a new page drops forward")
    req("back", "sl", origin="person"); settles("sl", ("abc", "d", "x", "true", "true", "false"), "sleep: Chromium's own back")
    req("back", "sl", origin="person"); settles("sl", ("ab", "c", "dx", "true", "true", "false"), "sleep: saved back past Chromium's first")
    check(last("history", "sl").get("origin") == "person", "sleep: the person's again after their step %s" % last("history", "sl").get("origin"))
    req("tab.destroy", "sl")
    req("tab.create", id="sl", url=page("c"), w=800, h=600, back=saved("ab"))
    req("back", "sl", origin="person"); settles("sl", ("a", "b", "c", "true", "true", "false"), "sleep: back before the woken page is there")
    req("tab.destroy", "sl")
    req("tab.create", id="sl", url=page("c"), w=800, h=600, back=saved("ab"))
    settles("sl", ("ab", "c", "", "true", "false", "false"), "sleep: awake again")
    req("back", "sl", origin="person"); req("back", "sl", origin="person")
    settles("sl", ("", "a", "bc", "false", "true", "false"), "sleep: back pressed twice goes two pages")
    req("tab.destroy", "sl")
    req("tab.create", id="sb", url=page("b"), w=800, h=600, back=json.dumps(["http://169.254.1.1/", "", ]))
    settles("sb", ("http://169.254.1.1/", "b", "", "true", "false", "false"), "sleep: link-local entry kept")
    req("back", "sb", origin="person"); settles("sb", ("http://169.254.1.1/", "b", "", "true", "false", "false"), "sleep: a refused saved address moves nothing")
    req("tab.destroy", "sb")
    req("tab.create", id="sm", url=page("m"), w=800, h=600, back="[1]")
    settles("sm", ("", "m", "", "false", "false", "false"), "sleep: a malformed list costs only the history")

    def ask(tab="sm"):
        r = req("sleep.check", tab)
        return r["result"] if r and r.get("ok") else {"error": r}
    none = {"input": "0", "media": "0", "post": "0"}
    check(ask() == none, "sleep.check: an untouched page with prefilled fields %s" % ask())
    def click(x, y):
        for p in ("down", "up"): req("remoteinput", "sm", type="mouse", x=x / 800, y=y / 600, phase=p, button="left", clicks="1", mods="0")
    def fresh(q):
        m = mark(); req("nav", "sm", url=page(q))
        wait_event(ev("loading", "sm", loading="false"), m); time.sleep(0.4)
    click(100, 30); req("remoteinput", "sm", type="text", text="draft"); time.sleep(0.3)
    check(ask().get("input") == "1", "sleep.check: typed, still focused %s" % ask())
    click(700, 500); time.sleep(0.3)
    check(ask().get("input") == "1", "sleep.check: typed and left %s" % ask())
    fresh("n"); check(ask() == none, "sleep.check: gone with the page %s" % ask())
    click(100, 130); req("remoteinput", "sm", type="text", text="rich"); click(700, 500); time.sleep(0.3)
    check(ask().get("input") == "1", "sleep.check: rich text left %s" % ask())
    fresh("o"); click(100, 230); time.sleep(0.8)
    check(ask() == dict(none, media="1"), "sleep.check: sound playing %s" % ask())
    click(300, 230); time.sleep(0.3)
    check(ask() == none, "sleep.check: muted sound %s" % ask())
    fresh("loose"); click(100, 230); time.sleep(1.5)
    check(ask() == dict(none, media="1"), "sleep.check: sound from an element outside the page %s" % ask())
    fresh("q"); check(ask() == none, "sleep.check: that sound went with its page %s" % ask())
    fresh("shadow"); click(60, 430); req("remoteinput", "sm", type="text", text="deep"); time.sleep(0.3)
    check(ask().get("input") == "1", "sleep.check: a web component's field in a frame, still focused %s" % ask())
    fresh("p"); m = mark(); click(100, 330); wait_event(ev("loading", "sm", loading="false"), m); time.sleep(0.4)
    check(ask() == dict(none, post="1") and last("history", "sm").get("post") == "1", "sleep.check: a form's result %s" % ask())
    check(not req("sleep.check", "sm", x="1")["ok"], "sleep.check takes no args")
    r = req("capture", "sm", format="jpeg")
    check(r["ok"] and r["result"]["type"] == "image/jpeg" and base64.b64decode(r["result"]["data"])[:2] == b"\xff\xd8", "capture as JPEG")
    check(not req("capture", "sm", format="png")["ok"], "capture refuses another format")
    req("tab.destroy", "sm")

# Background (#1667, page_background.h): a hidden page stops drawing and keeps its timers and requests; every use brings it
# back before it runs; a page in use or with sound is not hidden. PBH_SLEEP=1 runs it too.
def background_block():
    def cpu():
        o = subprocess.run(["ps", "-o", "time=", "-p", ",".join(map(str, pids()))], capture_output=True, text=True).stdout
        return sum(functools.reduce(lambda t, x: t * 60 + float(x), l.strip().split(":"), 0.0) for l in o.splitlines())
    def cost(seconds=5):
        c, t = cpu(), time.time(); time.sleep(seconds)
        return 100 * (cpu() - c) / (time.time() - t)
    base = cost()  # the other tabs of this run
    m = mark(); req("tab.create", id="bg", url=ORIGIN + "/background.html", w=800, h=600)
    # Before any cdp call: an agent's tab may not load a loopback page.
    check(wait_event(ev("loading", "bg", loading="false"), m) is not None, "background: page loaded")
    hidden = lambda: req("stats")["result"]["pages_background"] == "1"
    def count():
        r, m = cdp("bg", "Runtime.evaluate", expression="JSON.stringify(n)", returnByValue=True)
        try: return json.loads(m["result"]["result"]["value"])
        except Exception: return {"raf": 0, "timer": 0, "poll": 0, "vis": [], "keys": ""}
    check(poll(lambda: count()["raf"] > 0), "background: it draws")
    def hide(rest=5.2):
        time.sleep(rest)
        r = req("background", "bg", on="true")
        return r["result"]["background"] if r["ok"] else r
    check(hide(0) == "0" and not hidden(), "background: a page just used stays")
    shown = cost() - base
    before = count()
    check(hide() == "1" and hidden(), "background: an idle page is hidden")
    back = cost() - base
    check(req("capture", "bg", format="jpeg")["ok"] and req("sleep.check", "bg")["ok"] and hidden(), "background: capture and sleep.check leave it hidden")
    check(shown > 5 and back < shown / 3, "background: CPU %.1f%% shown, %.1f%% hidden (other tabs %.1f%%)" % (shown, back, base))
    after = count()
    check(not hidden(), "background: an agent's call brings it back")
    ran = after["timer"] - before["timer"]
    check(ran > 80 and after["poll"] - before["poll"] > 5, "background: timers (%d) and requests (%d) went on" % (ran, after["poll"] - before["poll"]))
    check(poll(lambda: count()["raf"] > after["raf"] + 5) and count()["vis"][-2:] == ["hidden", "visible"], "background: it draws again")
    for name, use in (("viewer", lambda: req("viewer", "bg", attached="true")), ("screencast", lambda: req("screencast", "bg", on="true", maxw=400, maxh=300)),
                      ("inspector", lambda: req("inspector.open", "bg"))):
        check(hide() == "1", "background: hidden before the %s" % name)
        use()
        check(not hidden(), "background: the %s brings it back" % name)
        check(hide() == "0" and not hidden(), "background: not while in use by the %s" % name)
        {"viewer": lambda: req("viewer", "bg", attached="false"), "screencast": lambda: req("screencast", "bg", on="false"),
         "inspector": lambda: req("inspector.close", "bg")}[name]()
    req("input", "bg", type="focus", on="true")
    check(hide() == "1", "background: a focused page")
    r = req("input", "bg", type="key", phase="down", code=0, chars="a", charsIgnoring="a", mods=0)
    req("input", "bg", type="key", phase="up", code=0, chars="a", charsIgnoring="a", mods=0)
    check(poll(lambda: count()["keys"] == "a"), "background: back with its focus, the first key reaches it %s %s" % (count().get("keys"), r))
    check(hide() == "1" and req("background", "bg", on="false")["ok"] and not hidden(), "background: off")
    check(hide(0) == "0" and not hidden(), "background: an ask right after off is refused")
    cdp("bg", "Runtime.evaluate", expression="sound()", userGesture=True); time.sleep(0.3)
    check(hide() == "0", "background: a page playing sound stays")
    for bad in ({}, {"on": "1"}, {"on": "true", "x": "1"}): check(not req("background", "bg", **bad)["ok"], "background refuses %s" % bad)
    req("tab.destroy", "bg")

# Drags (page_drag.h), `find` (page_find.h) and ⌘-key editing commands on tests/page/drag.html (600 x 500, boxes placed by
# hand: #img 20,20 100x100; #box 20,200 100x60 draggable; #target 300,20 100x100; #ta a text area).
DRAG_ONLY = os.environ.get("PBH_DRAG") == "1"
def drag_block():
    def load(url):
        m = mark(); req("nav", "dr", url=url)
        done = wait_event(ev("url", "dr"), m, timeout=15) and wait_event(ev("loading", "dr", loading="false"), m, timeout=15)
        poll(lambda: js("document.readyState + typeof log") == "completeobject")
        time.sleep(0.7)  # Chromium drops input until a new page has painted
        return done is not None and js("location.href") == url
    def js(expr):
        r, m = cdp("dr", "Runtime.evaluate", expression=expr, returnByValue=True)
        return m and m.get("result", {}).get("result", {}).get("value")
    def mouse(phase, x, y): return req("input", "dr", type="mouse", phase=phase, button="left", x=x, y=y, clicks=1)
    def rmouse(phase, x, y, button="left"):
        return req("remoteinput", "dr", type="mouse", phase=phase, button=button, x=x / 600, y=y / 500, clicks=0 if phase == "move" else 1, mods=0)
    def log(): time.sleep(0.3); return js("log.join(' ')")
    def drag(frm, to=(350, 60), end="up", send=mouse, step=0.03):
        js("log.length=0"); send("down", *frm)
        move = "drag" if send is mouse else "move"
        for k in range(1, 9):
            send(move, frm[0] + (to[0] - frm[0]) * k / 8, frm[1] + (to[1] - frm[1]) * k / 8); time.sleep(step)
        if end == "up": send("up", *to)
        return log()
    m = mark()
    req("tab.create", id="dr", url=ORIGIN + "/drag.html", w=600, h=500)
    check(wait_event(ev("loading", "dr", loading="false"), m, timeout=15) is not None, "drag: page loaded")
    req("viewer", "dr", attached="true"); req("input", "dr", type="focus", on="true"); time.sleep(0.3)
    box, img = (60, 230), (60, 60)
    def dropped(l): return l and "drop:target data:x|bar" in l and l.endswith("dragend:box:copy")
    l = drag(box); check(dropped(l), "drag: a draggable box drops on its target with its data: %s" % l)
    l = drag(img); check(l and "drop:target" in l and "text/uri-list" in l and "dragend:img" in l, "drag: an image drops: %s" % l)
    l = drag(box, to=(200, 400)); check(l and "drop:" not in l and l.endswith("dragend:box:none"), "drag: let go over nothing ends it: %s" % l)
    l = drag(box, step=0); check(l and l.count("dragend:box") == 1, "drag: a flick ends too: %s" % l)
    drag(box, end="")
    esc = [req("input", "dr", type="key", phase=ph, code=53) for ph in ("down", "up")]
    l = log(); check(all(r["ok"] for r in esc) and l.endswith("dragend:box:none") and "key" not in l, "drag: Escape ends it, the page sees no key: %s" % l)
    js("log.length=0"); mouse("up", 350, 60)
    for ph in ("down", "up"): req("input", "dr", type="key", phase=ph, code=53)
    l = log(); check(l and "keydown:Escape" in l and "keyup:Escape" in l, "drag: the next Escape is the page's: %s" % l)
    drag(box, end=""); req("viewer", "dr", attached="false")
    l = log(); check(l and l.endswith("dragend:box:none"), "drag: ends when the viewer leaves: %s" % l)
    req("viewer", "dr", attached="true"); mouse("up", 350, 60)
    drag(box, end=""); mouse("move", 100, 400)
    l = log(); check(l and "dragend:box:none" in l, "drag: a move without a button ends it: %s" % l)
    l = drag(box, send=rmouse); check(dropped(l), "drag: remote input drops on the target: %s" % l)
    l = drag(box); check(dropped(l), "drag: local input still does after it: %s" % l)
    js("log.length=0"); mouse("move", 300, 400); mouse("down", 350, 60); mouse("up", 350, 60)
    l = log(); check(l and "mousedown:target" in l and "mouseup:target" in l and "click:target" in l, "drag: clicks work after drags: %s" % l)
    check(load("http://localhost:%d/drag.html" % PORT), "drag: another site loaded")
    l = drag(box); check(dropped(l), "drag: works on another site: %s" % l)
    # Without the interception Chromium starts a system drag: refused, and nothing else breaks.
    load(ORIGIN + "/drag.html"); cdp("dr", "Input.setInterceptDrags", enabled=False)
    l = drag(box); check("system drag from" in open(errp).read(), "drag: a system drag is refused: %s" % l)
    cdp("dr", "Input.setInterceptDrags", enabled=True)
    check(load(ORIGIN + "/drag.html"), "drag: page loaded again")
    l = drag(box); check(dropped(l), "drag: works again after it: %s" % l)
    # ⌘-keys: the viewer's editing commands.
    def key(code, mods, ch, *sels, **a):
        for ph in ("down", "up"):
            extra = {"calls": json.dumps([{"op": "cmd", "sel": s} for s in sels])} if ph == "down" and sels else {}
            req("input", "dr", type="key", phase=ph, code=code, chars=ch, charsIgnoring=ch, mods=mods, **extra)
        time.sleep(0.15); return js("[ta.selectionStart,ta.selectionEnd,ta.value.length]+''")
    js("ta.focus();ta.setSelectionRange(6,6)"); mk = mark()
    rows = [(123, 9, "\uf702", "moveToLeftEndOfLineAndModifySelection:", "0,6,23"), (124, 8, "\uf703", "moveToRightEndOfLine:", "11,11,23"),
            (125, 8, "\uf701", "moveToEndOfDocument:", "23,23,23"), (126, 9, "\uf700", "moveToBeginningOfDocumentAndModifySelection:", "0,23,23")]
    for code, mods, ch, sel, want in rows:
        got = key(code, mods, ch, sel); check(got == want, "cmd key %s: %s (want %s)" % (sel, got, want))
    js("ta.setSelectionRange(6,6)"); got = key(51, 8, "", "deleteToBeginningOfLine:")
    check(got == "0,0,17", "cmd-delete deletes to the line's start: %s" % got)
    check(wait_event(ev("key.unhandled", "dr"), mk, timeout=0.5) is None, "a cmd key that edited is not handed back")
    # The app's own chords (Reload, Reload without the cache, Find…) come back, from a field and from the page.
    for focus in ("ta.focus()", "ta.blur()"):
        js(focus)
        for code, mods, ch in [(15, 8, "r"), (15, 9, "r"), (3, 8, "f"), (5, 9, "g")]:
            mk = mark(); key(code, mods, ch); e = wait_event(ev("key.unhandled", "dr"), mk, timeout=2)
            check(e and e["data"] == {"code": str(code), "chars": ch, "mods": str(mods)}, "cmd chord %s/%s after %s comes back %s" % (ch, mods, focus, e and e["data"]))
    got = []
    for fresh in ({}, {"fresh": "true"}):
        m = mark(); cached.pop("/drag.html", None); req("reload", "dr", **fresh)
        wait_event(ev("loading", "dr", loading="false"), m, timeout=15); got.append(cached.get("/drag.html"))
    check(got == ["max-age=0", "no-cache"], "reload: plain asks the cache, fresh doesn't %s" % got); time.sleep(0.7)
    # An error page (nothing listens there): ⌘R still comes back, from it and from the page of a host it can't reach.
    m = mark(); req("nav", "dr", url="http://localhost:1/"); wait_event(ev("loading", "dr", loading="false"), m, timeout=15); time.sleep(0.7)
    mk = mark(); key(15, 8, "r")
    check(wait_event(ev("key.unhandled", "dr"), mk, timeout=2) is not None, "cmd-R comes back from an error page")
    check(load(ORIGIN + "/drag.html"), "error page: left")
    # Find.
    def find(**a): r = req("find", "dr", **a); return (r["result"].get("count"), r["result"].get("active")) if r and r["ok"] else r and r["code"]
    t = time.time(); got = [find(text="needle"), find(text="needle"), find(text="needle"), find(text="needle", back="true")]
    check(got == [("3", "1"), ("3", "2"), ("3", "3"), ("3", "2")], "find: counts and steps %s (%.2fs)" % (got, time.time() - t))
    got = find(text="NEEDLE one"); check(got == ("1", "1"), "find: another text, any case %s" % (got,))
    got = [find(text="no such text"), find(text="no such text")]; check(got == [("0", "0")] * 2, "find: nothing %s" % got)
    check(find(text="") == ("0", "0") and find(text="needle")[0] == "3", "find: ended, then found again")
    check([find(), find(text="a", back="false"), find(text="a", x="1"), find(text="a" * 1025)] == ["invalidRequest"] * 4, "find: malformed refused")
    m = mark(); load(ORIGIN + "/tall.html"); check(find(text="needle") == ("0", "0"), "find: the next page is searched anew")
    req("tab.destroy", "dr")

# Two-finger history swipe (#374, swipe_nav.h). PBH_SWIPE=1: only ready + t1 + this block. Tab sw: tall.html?first then
# tall.html (no horizontal scroll). A phased horizontal gesture (begin 8 + 12 x 30 pt, 16 ms apart, end, then momentum)
# at the left edge goes back; the mirror one right after goes forward (url events). After each history step (swipes and
# the back op) the viewer sees the shown page and a wheel reaches it (a back/forward cache restore keeps the left
# page as a hidden view first in the window: measured, ctx and input went to it). No navigation for: a page with
# overscroll-behavior-x none, a gesture the page scrolls first (wide page at scrollX 300: it ends at 0, the edge, still
# no navigation), a gesture short of the travel threshold (8 + 2 x 30), a phase-less wheel. Hooks installed (no "swipe
# navigation off").
SWIPE_ONLY = os.environ.get("PBH_SWIPE") == "1"
def swipe_block():
    first, second = ORIGIN + "/tall.html?first", ORIGIN + "/tall.html"
    m_s = mark()
    req("tab.create", id="sw", url=first, w=600, h=500)
    check(wait_event(ev("loading", "sw", loading="false"), m_s, timeout=15) is not None, "swipe: first page loaded")
    m_s = mark()
    req("nav", "sw", url=second)
    check(wait_event(ev("loading", "sw", loading="false", back="true"), m_s, timeout=15) is not None, "swipe: second page loaded, back possible")
    req("input", "sw", type="focus", on="true")
    time.sleep(0.5)
    def sw(**a): return req("input", "sw", type="scroll", x=300, y=250, dy=0, precise="true", **a)
    def js(expr):
        r, m = cdp("sw", "Runtime.evaluate", expression=expr, returnByValue=True)
        return m and m.get("result", {}).get("result", {}).get("value")
    def gesture(dx, n=12, momentum=0):
        rs = [sw(phase="begin", dx=8 if dx > 0 else -8)]
        for i in range(n): rs.append(sw(phase="change", dx=dx)); time.sleep(0.016)
        rs.append(sw(phase="end", dx=0))
        for i in range(momentum): rs.append(sw(momentum="begin" if i == 0 else "change", dx=dx)); time.sleep(0.016)
        if momentum: rs.append(sw(momentum="end", dx=0))
        return all(r and r["ok"] for r in rs)
    def url_after(m, timeout):
        e = wait_event(ev("url", "sw"), m, timeout=timeout)
        return e and e["data"]["url"]
    def settle():
        time.sleep(0.6)
        return js("location.href")
    def last_ctx():
        with cv: cs = [e["data"]["id"] for e in allev if e["event"] == "ctx" and e.get("tab") == "sw"]
        return cs[-1] if cs else None
    def shown(what, ctx_before):
        # The page now shown is the one the viewer sees and input reaches (a back/forward cache restore keeps the page
        # it left as a hidden view with its own layer, first in the window: measured, both went to it).
        # Its own context: a new id is what makes the viewer drop input queued for the old page and send the focus again.
        end = time.time() + 3
        while time.time() < end and last_ctx() == ctx_before: time.sleep(0.05)
        hidden = req("stats")["result"]["surfaces_hidden"]
        check(hidden == "0", "%s: the viewer sees the shown page (%s tabs show a hidden one)" % (what, hidden))
        check(ctx_before is not None and last_ctx() != ctx_before, "%s: the shown page's context goes out (%s -> %s)" % (what, ctx_before, last_ctx()))
        js("window.__sw = 0, addEventListener('wheel', e => e.isTrusted && __sw++, {passive: true}), 1")
        for i in range(3): req("input", "sw", type="scroll", x=300, y=250, dx=0, dy=-20, precise="true"); time.sleep(0.016)
        time.sleep(0.4)
        n = js("__sw")
        check(isinstance(n, int) and n >= 1, "%s: a wheel reaches the shown page (%s)" % (what, n))
    # Held short of the threshold: the page doesn't move (a rubber band shows the page's edge as a gutter: one jump of the
    # whole page as the fingers start), and the viewer hears how far the swipe is, then that it is over.
    def edges():
        r, m = cdp("sw", "Page.captureScreenshot", format="png")
        im = Image.open(io.BytesIO(base64.b64decode(m["result"]["data"]))).convert("RGB")
        return [im.getpixel((x, 100)) for x in (0, 1, im.size[0] - 2, im.size[0] - 1)]
    still = edges()
    for dx, want in ((12, "back"), (-12, None)):  # no forward history yet: nothing to show
        m_g = mark()
        sw(phase="begin", dx=dx)
        for i in range(8): sw(phase="change", dx=dx); time.sleep(0.016)
        time.sleep(0.2)
        held = edges()
        sw(phase="end", dx=0)
        check(held == still, "swipe %+d held: the page stays where it is (%s, %s)" % (dx, still, held))
        time.sleep(0.3)
        with cv: steps = [(e["data"]["dir"], float(e["data"]["progress"])) for e in allev[m_g:] if e["event"] == "swipe"]
        if want:
            ps = [v for d, v in steps[:-1]]
            check(len(ps) > 3 and {d for d, v in steps[:-1]} == {want} and ps == sorted(ps) and abs(ps[-1] - 0.72) < 0.01
                  and steps[-1] == ("", 0), "swipe events follow the fingers, then end (%s)" % steps)
        else:
            check(steps == [], "no history that way: no swipe events (%s)" % steps)
    check(settle() == second, "a held swipe let go early does not navigate")
    c0 = last_ctx()
    m_g = mark()
    ok = gesture(30, momentum=20)
    check(ok and url_after(m_g, 5) == first, "swipe right at the left edge (+ momentum) goes back (%s)" % url_after(m_g, 0))
    check(wait_event(ev("loading", "sw", loading="false", forward="true"), m_g, timeout=10) is not None, "swipe back: forward now possible")
    shown("swipe back", c0)
    time.sleep(0.3)
    c0 = last_ctx()
    m_g = mark()
    ok = gesture(-30)
    check(ok and url_after(m_g, 5) == second, "swipe left at the right edge goes forward (%s)" % url_after(m_g, 0))
    wait_event(ev("loading", "sw", loading="false"), m_g, timeout=10)
    shown("swipe forward", c0)
    time.sleep(0.3)
    js("document.documentElement.style.overscrollBehaviorX = 'none', 1")
    time.sleep(0.5)  # measured: a gesture right after the change still read overscroll-behavior auto (not committed yet)
    m_g = mark()
    gesture(30)
    check(url_after(m_g, 1.5) is None and settle() == second, "overscroll-behavior-x none: no navigation")
    js("document.documentElement.style.overscrollBehaviorX = '', document.body.style.width = '3000px', scrollTo(300, 0), 1")
    time.sleep(0.3)
    m_g = mark()
    gesture(30)
    sx = js("scrollX")
    check(url_after(m_g, 1.5) is None and sx == 0 and settle() == second, "a gesture the page scrolls first never navigates, even at the edge (scrollX %s)" % sx)
    js("document.body.style.width = '', scrollTo(0, 0), 1"); time.sleep(0.3)
    m_g = mark()
    gesture(30, n=2)
    check(url_after(m_g, 1.5) is None and settle() == second, "a short swipe (68 pt) does not navigate")
    m_g = mark()
    for i in range(12): sw(dx=30); time.sleep(0.016)
    check(url_after(m_g, 1.5) is None and settle() == second, "a phase-less wheel does not navigate")
    check("swipe navigation off" not in open(errp).read(), "swipe hooks installed (encodings as measured)")
    # The toolbar's back op restores from the same cache: same rule.
    c0 = last_ctx()
    m_g = mark()
    req("back", "sw", origin="person")
    check(url_after(m_g, 5) == first, "back op goes back")
    wait_event(ev("loading", "sw", loading="false"), m_g, timeout=10)
    shown("back op", c0)
    # The page after it crashes, and Back shows the one Chromium kept: its picture comes back though it draws nothing new.
    RENDERER = "Percolator Browser Host Helper (Renderer)"
    m_g = mark()
    req("nav", "sw", url=ORIGIN + "/tall.html?third")
    wait_event(ev("loading", "sw", loading="false"), m_g, timeout=10); time.sleep(0.5)
    m_c = mark()
    for x in sorted(pids(RENDERER), reverse=True):  # newest first: this page's, or a spare one
        os.kill(x, signal.SIGKILL)
        if wait_event(ev("tab.crashed", "sw"), m_c, timeout=0.7): break
    check(wait_event(ev("tab.crashed", "sw"), m_c, timeout=0) is not None, "the third page crashed")
    time.sleep(0.3)
    check(wait_event(ev("ctx", "sw"), m_c, timeout=0) is None, "the crashed page is not shown again")
    m_g = mark()
    req("back", "sw", origin="person")
    check(url_after(m_g, 5) == first, "back after a crash goes back")
    check(wait_event(ev("ctx", "sw"), m_g, timeout=3) is not None, "back after a crash: the shown page's context goes out")
    req("tab.destroy", "sw")

def inspector_block():
    m_i = mark()
    req("tab.create", id="ins", url=ORIGIN + "/index.html", w=800, h=600)
    check(wait_event(ev("loading", "ins", loading="false"), m_i, timeout=15) is not None, "inspector: page loaded")
    w_before = windows()
    st = nstats()
    check(st.get("inspector_listening") == "0" and bridge_port() is None, "inspector: no listener before the first open")
    m_o = mark()
    r = req("inspector.open", "ins")
    check(r and r["ok"] and r.get("result", {}) in ({}, None), "inspector.open ok, empty result %s" % r)
    port = bridge_port()
    check(port is not None and nstats().get("inspector_listening") == "1", "inspector: loopback listener up (port %s)" % port)
    c = wait_event(ev("ctx", "ins#inspector"), m_o, timeout=15)
    check(c is not None and int(c["data"]["id"]) != 0, "inspector surface ctx event on ins#inspector %s" % (c and c["data"]))
    check(poll(lambda: nstats().get("inspector_connected") == "1"), "frontend connected over the bridge %s" % nstats())
    check(poll(lambda: domains().get("DOM", 0) > 0), "frontend fed: DOM replies/events (Elements tree) %s" % domains())
    check(windows() == w_before + 1, "inspector surface = one more window (%d -> %d)" % (w_before, windows()))
    # The surface's own page events never go out (its url holds the secret).
    time.sleep(0.5)
    leaked = [e for e in allev[m_o:] if e.get("tab") == "ins#inspector" and e["event"] in ("title", "url", "loading", "favicon", "nav.blocked")]
    check(not leaked, "no title/url/loading/favicon/nav.blocked from the surface %s" % leaked[:3])
    # Network panel: a person reload of the inspected page reaches the frontend.
    n0 = domains().get("Network", 0)
    m_r = mark()
    req("reload", "ins")
    wait_event(ev("loading", "ins", loading="false"), m_r, timeout=15)
    check(poll(lambda: domains().get("Network", 0) > n0), "Network events of the reload reach the frontend (%d -> %d)" % (n0, domains().get("Network", 0)))
    # Agent cdp on the same tab: works, and sees no inspector-only domain (Runtime.consoleAPICalled, Network.*, ...).
    m_a = mark()
    r, m = cdp("ins", "Runtime.evaluate", expression="1+1")
    check(m and m.get("result", {}).get("result", {}).get("value") == 2, "agent cdp works while the inspector is open %s" % m)
    rt0 = domains().get("Runtime", 0)
    cdp("ins", "Runtime.evaluate", expression="console.log('pbh-inspector'); fetch('/hit/insp').catch(()=>0); 1")
    check(poll(lambda: domains().get("Runtime", 0) > rt0), "console message reaches the frontend (Runtime %d -> %d)" % (rt0, domains().get("Runtime", 0)))
    r, m = cdp("ins", "DOM.getDocument")
    check(m and "result" in m and m["result"].get("root"), "agent DOM.getDocument answered under its own id %s" % (m and list(m)))
    r, m = cdp("ins", "DOM.disable")
    check(m and m.get("result") == {}, "agent DOM.disable while the inspector has DOM: answered {} %s" % m)
    check(int(nstats().get("inspector_swallowed", "0")) >= 1, "swallowed disable counted %s" % nstats().get("inspector_swallowed"))
    time.sleep(1)
    agent_ev = [json.loads(e["data"]["m"])["method"] for e in allev[m_a:] if e["event"] == "cdp" and e.get("tab") == "ins"]
    bad = [x for x in agent_ev if x.startswith(INSPECTOR_ONLY_DOMAINS)]
    check(not bad, "agent cdp{m} saw no inspector-only event (%d events, bad %s)" % (len(agent_ev), bad[:5]))
    # Surface addressing.
    r = req("geometry", "ins#inspector", w=640, h=480)
    check(r and r["ok"], "geometry on the surface %s" % r)
    r = req("viewer", "ins#inspector", attached="true")
    check(r and r["ok"] and r["result"]["attached"] == "true", "viewer on the surface %s" % r)
    req("viewer", "ins#inspector", attached="false")
    for op, a in (("cdp", {"m": json.dumps({"method": "Runtime.evaluate", "params": {"expression": "1"}})}),
                  ("nav", {"url": ORIGIN + "/"}), ("tab.destroy", {}), ("screencast", {}), ("inspector.open", {})):
        r = req(op, "ins#inspector", **a)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "%s on the surface -> invalidRequest %s" % (op, r))
    r = req("geometry", "nope#inspector", w=100, h=100)
    check(r and not r["ok"] and r["code"] == "unknownTab", "geometry on an unknown surface -> unknownTab %s" % r)
    r = req("tab.create", id="a#inspector", w=100, h=100)
    check(r and not r["ok"] and r["code"] == "invalidRequest", "tab.create with '#' in the id refused %s" % r)
    r = req("inspector.open", "ins", x="1")
    check(r and not r["ok"] and r["code"] == "invalidRequest", "inspector.open with args refused %s" % r)
    r = req("inspector.open", "ins")
    check(r and r["ok"] and nstats().get("inspectors") == "1", "second inspector.open = same surface (inspectors 1)")
    r = req("remoteinput", "ins#inspector", type="mouse", phase="move", x="0.5", y="0.5", button="none", clicks="0", mods="0")
    print("remoteinput on the surface:", r)
    mi = Media()
    mi.ctl("encode", tab="ins#inspector", sid="vi", bitrate=1000000, fps=30, maxPixels=640 * 360)
    check(mi.recv(lambda r: r["sid"] == "vi" and r["flags"] & 1, diag="inspector media") is not None, "media encode of the surface streams a keyframe")
    # Bridge: wrong secret, other paths: closed without a byte.
    if port:
        check(ws_refused(port, "/inspector/" + secrets.token_hex(16)), "wrong bridge secret closed without a reply")
        check(ws_refused(port, "/json"), "/json closed without a reply (no target list)")
        check(int(nstats().get("inspector_refused", "0")) >= 2, "refused connections counted %s" % nstats().get("inspector_refused"))
    log = open(errp).read()
    check("/inspector/" not in log and "devtools_app.html" not in log, "bridge path / frontend url never logged")
    # Close: surface gone (no inspector.closed for a requested close), media ended, agent cdp fine, no Network for anyone.
    m_c = mark()
    r = req("inspector.close", "ins")
    check(r and r["ok"], "inspector.close ok %s" % r)
    rc = mi.recv(lambda r: r["sid"] == "vi" and r["flags"] == 0x80)
    check(rc and rc["payload"] == b"tabClosed", "surface media session ended tabClosed %s" % ((rc and rc["payload"]),))
    mi.close()
    check(poll(lambda: nstats().get("inspectors") == "0" and nstats().get("inspectors_closing") == "0"), "surface released %s" % nstats())
    check(poll(lambda: windows() == w_before), "surface window released (%d)" % windows())
    check(wait_event(ev("inspector.closed"), m_c, timeout=0.5) is None, "no inspector.closed for a requested close")
    r = req("geometry", "ins#inspector", w=100, h=100)
    check(r and not r["ok"] and r["code"] == "unknownTab", "closed surface -> unknownTab %s" % r)
    m_n = mark()
    r, m = cdp("ins", "Runtime.evaluate", expression="fetch('/hit/after').catch(()=>0); 3")
    check(m and m.get("result", {}).get("result", {}).get("value") == 3, "agent cdp after the inspector closed %s" % m)
    time.sleep(1)
    after = [json.loads(e["data"]["m"])["method"] for e in allev[m_n:] if e["event"] == "cdp" and e.get("tab") == "ins"]
    check(not [x for x in after if x.startswith(INSPECTOR_ONLY_DOMAINS)], "no inspector-only event to the agent after close %s" % after[:5])
    r = req("inspector.close", "ins")
    check(r and r["ok"], "inspector.close without one = ok")
    # Reopen, then destroy the tab with it open: both browsers go.
    r = req("inspector.open", "ins")
    check(r and r["ok"] and poll(lambda: nstats().get("inspector_connected") == "1"), "reopened inspector connects")
    req("tab.destroy", "ins")
    check(poll(lambda: nstats().get("inspectors") == "0" and nstats().get("inspectors_closing") == "0" and nstats().get("closing") == "0"),
          "tab.destroy with an open inspector releases both %s" % nstats())
    check(poll(lambda: windows() == w_before - 1), "tab + surface windows released (%d)" % windows())

def media_rounds(n):
    for i in range(n):
        if n > 1: print("== media round %d/%d" % (i + 1, n), flush=True)
        media_round("" if n == 1 else "_%d" % i, 3 if n == 1 else 2)

def media_round(x, op_secs):
    r = req("screencast", "t1", on="true", maxw=1280, maxh=800)
    check(r["ok"], "screencast on %s" % r)
    time.sleep(op_secs)
    st = req("screencast", "t1")
    print("screencast stats:", st)
    r = req("screencast", "t1", on="false")
    print("screencast summary:", r)
    copied = float(r["result"].get("copy_ms_avg", "0"))
    check(0 < copied < 8, "a frame is read within its slot (%s ms)" % copied)
    # Chromium's GPU process dies: a new one, told the same (helper.cc), and the page is drawn again (#325).
    gpu = pids("--type=gpu-process")
    for pid in gpu: os.kill(pid, signal.SIGKILL)
    end = time.time() + 10
    while time.time() < end and not [x for x in pids("--type=gpu-process") if x not in gpu]: time.sleep(0.1)
    time.sleep(1)
    req("screencast", "t1", on="true", maxw=1280, maxh=800); time.sleep(1.5)
    after = req("screencast", "t1", on="false")["result"]
    check(len(gpu) == 1 and int(after.get("frames_captured", "0")) > 10, "GPU process killed: the page keeps drawing %s" % after)
    check(r["ok"] and int(r["result"].get("frames_encoded", "0")) > 0, "screencast encoded frames (%s, %s fps)" % (r["result"].get("frames_encoded"), r["result"].get("delivered_fps")))

    # Second connection (auth, then `media`), per-viewer encoder sessions on one cast, binary records.
    m = Media()
    check(m.ok(), "media handshake %s %s" % (m.auth, m.ready))
    check(req("stats")["result"].get("media") == "1", "stats media 1 with a media connection")
    v1, v2, v3, v4, v5 = ("v%d%s" % (k, x) for k in range(1, 6))
    m.ctl("encode", tab="t1", sid=v1, bitrate=2000000, fps=30, maxPixels=1280 * 720)
    r1 = m.recv(lambda r: r["sid"] == v1, diag="first record of " + v1)
    check(r1 and r1["flags"] & 1 and 0 < r1["w"] * r1["h"] <= 1280 * 720 and r1["payload"][:4] != b"\0\0\0\0",
          "media v1 first record is a keyframe within its budget %s" % ((r1 and (r1["flags"], r1["w"], r1["h"], len(r1["payload"]))),))
    # A second, smaller viewer on the same cast: its own keyframe at its own budget.
    m.ctl("encode", tab="t1", sid=v2, bitrate=300000, fps=30, maxPixels=320 * 180)
    r2 = m.recv(lambda r: r["sid"] == v2, diag="first record of " + v2)
    check(r2 and r2["flags"] & 1 and 0 < r2["w"] * r2["h"] <= 320 * 180, "media v2 keyframe at its smaller budget %s" % ((r2 and (r2["w"], r2["h"])),))
    check(req("stats")["result"].get("media_sessions") == "2", "stats media_sessions 2")
    m.recs.clear()
    m.ctl("keyframe", sid=v1)
    rk = m.recv(lambda r: r["sid"] == v1 and r["flags"] & 1, diag="keyframe of " + v1)
    check(rk is not None, "media keyframe request answered")
    m.ctl("hold", sid=v2, on="true"); m.ctl("rate", sid=v2, bitrate=400000, fps=15); m.ctl("ltr", sid=v2, tokens="1,2")
    m.ctl("hold", sid=v2, on="false"); m.ctl("refresh", sid=v2); m.ctl("bogus", sid=v2); m.ctl("keyframe", sid="nobody")
    check(req("hello")["ok"], "hello after hold/rate/ltr/refresh/bogus/unknown sid")
    # Keyframe requests are paced like frames (at most fps a second per session): 50 asks in a burst, far fewer keyframes.
    m.recs.clear()
    for _ in range(50): m.ctl("keyframe", sid=v1)
    time.sleep(1.0); m.recv(lambda r: False, timeout=0.3)
    keys = [r for r in m.recs if r["sid"] == v1 and r["flags"] & 1]
    check(1 <= len(keys) <= 40, "50 keyframe asks in a burst stay paced (%d keyframes in ~1.3 s)" % len(keys))
    # Replace on the same tab (encode naming a live sid): swapped in place, the cast keeps running, a keyframe follows.
    log0 = len(host_log_tail(100000))
    m.recs.clear()
    m.ctl("encode", tab="t1", sid=v1, bitrate=1500000, fps=30, maxPixels=640 * 360)
    rr = m.recv(lambda r: r["sid"] == v1 and r["flags"] & 1 and r["w"] * r["h"] <= 640 * 360, diag="replaced " + v1)
    after = open(errp).read().splitlines()[log0:]
    check(rr is not None and any("replaces session %s in place" % v1 in l for l in after) and not any("stopped (no session left)" in l for l in after)
          and media_sessions_settle("2"), "media replace on the same tab: in place, cast kept, keyframe at the new budget")
    m.ctl("stop", sid=v1)
    time.sleep(0.3); m.recv(lambda r: False, timeout=0.1); m.recs.clear()
    m.ctl("encode", tab="t1", sid=v1, bitrate=2000000, fps=30, maxPixels=1280 * 720)
    re_ = m.recv(lambda r: r["sid"] == v1)
    check(re_ and re_["flags"] == 0x80 and re_["payload"] == b"invalidRequest", "media stopped sid never reused (ended invalidRequest) %s" % ((re_ and (re_["flags"], re_["payload"])),))
    m.ctl("encode", tab="nope", sid=v3, bitrate=2000000, fps=30, maxPixels=1280 * 720)
    r3 = m.recv(lambda r: r["sid"] == v3)
    check(r3 and r3["flags"] == 0x80 and r3["payload"] == b"unknownTab", "media encode on an unknown tab ended unknownTab %s" % ((r3 and r3["payload"]),))
    # Encode before the page exists (queued), then the tab goes: keyframe, then ended tabClosed.
    mt = "mt" + x
    req("tab.create", id=mt, url=ORIGIN + "/index.html", w=400, h=300)
    m.ctl("encode", tab=mt, sid=v4, bitrate=1000000, fps=30, maxPixels=400 * 300 * 4)
    r4 = m.recv(lambda r: r["sid"] == v4, timeout=10, diag="first record of queued " + v4)
    check(r4 and r4["flags"] & 1, "media encode queued until the page exists, then a keyframe %s" % ((r4 and r4["flags"]),))
    req("tab.destroy", mt)
    r4e = m.recv(lambda r: r["sid"] == v4 and r["flags"] == 0x80)
    check(r4e and r4e["payload"] == b"tabClosed", "media session of a destroyed tab ended tabClosed %s" % ((r4e and r4e["payload"]),))
    media_still(m, x)
    media_picture(m, x)
    # The media connection goes while v2's frames flow (t1 animates): every session ends, the cast stops, and a new
    # connection (the daemon reconnecting) works.
    m.recs.clear()
    t_fl = time.time()
    def v2_frames(): return sum(1 for r in m.recs if r["sid"] == v2 and not r["flags"] & 0x80)
    while v2_frames() < 3 and time.time() - t_fl < 10: m.recv(lambda r: False, timeout=0.1)
    check(v2_frames() >= 3, "v2 frames flowing before the media connection closes (%d in %.1f s)" % (v2_frames(), time.time() - t_fl))
    log0 = len(host_log_tail(100000))
    m.close()
    time.sleep(0.5)
    st = req("stats")["result"]
    check(st.get("media") == "0" and st.get("media_sessions") == "0", "media connection closed with frames in flight: no session left %s" % {k: st.get(k) for k in ("media", "media_sessions")})
    after = open(errp).read().splitlines()[log0:]
    check(any("stopped (no session left)" in l for l in after), "media connection lost: the cast stopped (log)")
    m = Media()
    check(m.ok(), "media reconnect after a loss: handshake")
    m.ctl("encode", tab="t1", sid=v5, bitrate=1000000, fps=30, maxPixels=640 * 360)
    r5 = m.recv(lambda r: r["sid"] == v5, diag="first record after reconnect " + v5)
    check(r5 and r5["flags"] & 1, "media reconnect: a new session gets a keyframe %s" % ((r5 and r5["flags"]),))
    m.close()
    time.sleep(0.5)
    st = req("stats")["result"]
    check(st.get("media") == "0" and st.get("media_sessions") == "0", "media connection closed: no session left %s" % {k: st.get(k) for k in ("media", "media_sessions")})

def media_picture(m, x):
    # #1521: a viewer that asks for stills gets one PNG of the settled page at the page's own pixels, of the content its
    # newest frame shows, and no more while the page stays (the capture itself makes Chromium cast an identical frame).
    # One that doesn't ask gets no still and no content id.
    mp = "mp" + x
    mk = mark()
    req("tab.create", id=mp, url=ORIGIN + "/still.html", w=400, h=300)
    check(wait_event(ev("loading", mp, loading="false"), mk, timeout=15) is not None, "still picture: page loaded")
    a, b = "pa" + x, "pb" + x
    m.ctl("encode", tab=mp, sid=a, bitrate=4000000, fps=30, maxPixels=400 * 300 * 4, stills="true")
    m.ctl("encode", tab=mp, sid=b, bitrate=4000000, fps=30, maxPixels=400 * 300 * 4)
    s = m.recv(lambda r: r["sid"] == a and r["flags"] & 0x20, timeout=10, diag="still picture")
    png = s["payload"] if s else b""
    size = (int.from_bytes(png[16:20], "big"), int.from_bytes(png[20:24], "big"))
    check(s and png[:8] == b"\x89PNG\r\n\x1a\n" and size == (s["w"], s["h"]) and size[0] >= 400 and size[0] * 3 == size[1] * 4,
          "still picture: a PNG of the page at its own pixels %s, %d bytes" % (size, len(png)))
    m.recv(lambda r: False, timeout=3)
    video = [r for r in m.recs if r["sid"] == a and not r["flags"] & 0x20]
    check(video and s and video[-1]["content"] == s["content"], "still picture: of the newest frame's content")
    check(not [r for r in m.recs if r["sid"] == a and r["flags"] & 0x20], "still picture: one only while the page stays")
    plain = [r for r in m.recs if r["sid"] == b]
    check(plain and not [r for r in plain if r["flags"] & 0x30], "still picture: none, and no content ids, unasked")
    m.ctl("stop", sid=a); m.ctl("stop", sid=b)
    req("tab.destroy", mp)

def media_still(m, x):
    # A still page (tests/page/still.html, nothing animates): Chromium casts on change only. The first session gets a
    # keyframe; after its stop (the cast stops) a new session (the cast starts again) must get a frame too, and so must
    # a second viewer added to the running cast.
    ms = "ms" + x
    mk = mark()
    req("tab.create", id=ms, url=ORIGIN + "/still.html", w=400, h=300)
    check(wait_event(ev("loading", ms, loading="false"), mk, timeout=15) is not None, "still page loaded")
    time.sleep(0.5)
    s1, s2, s3 = ("s%d%s" % (k, x) for k in range(1, 4))
    m.ctl("encode", tab=ms, sid=s1, bitrate=1000000, fps=30, maxPixels=400 * 300 * 4)
    a = m.recv(lambda r: r["sid"] == s1, diag="still page first record " + s1)
    check(a and a["flags"] & 1, "still page: first session gets a keyframe %s" % ((a and a["flags"]),))
    time.sleep(0.5); m.recv(lambda r: False, timeout=0.1)
    more = [r for r in m.recs if r["sid"] == s1]
    print("MEASURED still page: %d more records for %s in 0.6 s after its keyframe" % (len(more), s1))
    m.ctl("stop", sid=s1)
    time.sleep(0.4); m.recv(lambda r: False, timeout=0.1); m.recs.clear()
    m.ctl("encode", tab=ms, sid=s2, bitrate=1000000, fps=30, maxPixels=400 * 300 * 4)
    t = time.time()
    b = m.recv(lambda r: r["sid"] == s2, timeout=5, diag="still page record after a stop/start " + s2)
    print("MEASURED still page after stop + start: first record of %s %s in %.2f s" % (s2, b and b["flags"], time.time() - t))
    check(b and b["flags"] & 1, "still page: a new session after the cast stopped and restarted gets a keyframe %s" % ((b and b["flags"]),))
    m.ctl("encode", tab=ms, sid=s3, bitrate=300000, fps=30, maxPixels=200 * 150)
    c = m.recv(lambda r: r["sid"] == s3, timeout=5, diag="still page second viewer " + s3)
    check(c and c["flags"] & 1, "still page: a second viewer on the running cast gets a keyframe %s" % ((c and c["flags"]),))
    req("tab.destroy", ms)
    ends = [m.recv(lambda r, sid=sid: r["sid"] == sid and r["flags"] == 0x80) for sid in (s2, s3)]
    check(all(e and e["payload"] == b"tabClosed" for e in ends), "still page tab destroyed: both sessions ended tabClosed")


try:
    while not os.path.exists(sock):
        if p.poll() is not None: raise SystemExit("host exited early %s" % p.returncode)
        if time.time() - t0 > 15: raise SystemExit("no socket")
        time.sleep(0.02)
    # Liveness probe (the launcher's): connect + close, not an auth failure.
    pr = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); pr.connect(sock); pr.close()
    # A wrong token: closed, nothing answered.
    bad = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); bad.connect(sock); bad.settimeout(10)
    bad.sendall((json.dumps({"id": 1, "op": "auth", "args": {"token": secrets.token_hex(32)}}) + "\n").encode())
    try: got = bad.recv(4096)
    except Exception as e: got = repr(e).encode()
    check(got == b"", "wrong token closed silently %r" % got); bad.close()
    # A second host on the same socket while this one runs: the lock refuses it (exit 75).
    r2, w2 = os.pipe(); os.write(w2, (secrets.token_hex(32) + "\n").encode()); os.close(w2)
    second = subprocess.run([EXE, "--socket", sock, "--profile", prof, "--token-fd", str(r2)], pass_fds=(r2,),
                            capture_output=True, env={"HOME": os.environ["HOME"]}, cwd="/", timeout=30)
    os.close(r2)
    check(second.returncode == 75, "second host on the same socket exits 75 (%s)" % second.returncode)
    notok = subprocess.run([EXE, "--socket", sock + ".x", "--profile", prof], capture_output=True,
                           env={"HOME": os.environ["HOME"]}, cwd="/", timeout=30)
    check(notok.returncode == 64, "no --token-fd exits 64 (%s)" % notok.returncode)
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
    threading.Thread(target=reader, args=(s,), daemon=True).start()
    a = req("auth", token=TOKEN)
    check(a is not None and a.get("ok") is True and set(a) == {"id", "ok"}, "auth ok %s" % a)
    a2 = req("auth", token=TOKEN)
    check(a2 and not a2["ok"] and a2["code"] == "invalidRequest", "second auth -> invalidRequest %s" % a2)
    st0 = req("stats")
    check(bool(st0) and st0.get("result", {}).get("auth_failures") == "1", "stats auth_failures 1 (probe not counted) %s" % st0)
    check(bool(st0) and st0.get("result", {}).get("activity_held") == "0", "stats activity_held 0 before any tab %s" % st0)
    check(wait_event(ev("ready"), timeout=15) is not None, "ready (%.2fs)" % (time.time() - t0))
    w0 = windows(); print("windows before tabs:", w0)

    m0 = mark(); tc = time.time()
    r = req("tab.create", id="t1", url=ORIGIN + "/index.html", w=801, h=601)
    check(r and r["ok"], "tab.create t1 %s" % r)
    c = wait_event(ev("ctx", "t1"), m0)
    check(c is not None and int(c["data"]["id"]) != 0, "ctx event non-zero %s (%.2fs)" % (c, time.time() - tc))
    t = wait_event(ev("title", "t1", title="Percolator Browser Host Test"), m0)
    check(t is not None, "title event (%.2fs)" % (time.time() - tc))
    check(wait_event(ev("loading", "t1", loading="false"), m0) is not None, "loading false event")
    check(wait_event(ev("url", "t1"), m0) is not None, "url event")
    w1 = windows(); print("windows with t1:", w1)
    check(w1 == w0 + 1, "one window per tab (%d -> %d)" % (w0, w1))
    if MEDIA_STRESS:
        media_rounds(MEDIA_STRESS)
        raise StressDone()
    if REMOTE_KEYS:
        remote_keys()
        raise StressDone()
    if SECTION_ONLY:
        section_block()
        raise StressDone()
    if not SWIPE_ONLY and not INSPECTOR_ONLY and not SLEEP_ONLY and not DRAG_ONLY: notes_block()
    if NOTES_ONLY: raise StressDone()
    if not SWIPE_ONLY and not INSPECTOR_ONLY and not DRAG_ONLY: sleep_block()
    if SLEEP_ONLY:
        background_block()
        raise StressDone()
    swipe_block()
    if SWIPE_ONLY: raise StressDone()
    if not INSPECTOR_ONLY: drag_block()
    if DRAG_ONLY: raise StressDone()
    inspector_block()
    if INSPECTOR_ONLY: raise StressDone()
    background_block()  # opens an inspector: after inspector_block's "none yet"
    section_block()  # after the inspector's: it opens one, and that block starts from none

    r = req("tab.create", id="t1", url="about:blank")
    check(r and not r["ok"] and r["code"] == "tabExists", "duplicate id -> tabExists %s" % r)
    # ADR 0024: an agent reaches the private host it asks for (the daemon gates that), and no other from there.
    ma = mark()
    r = req("nav", "t1", url=ORIGIN + "/index.html?agent", origin="agent")
    check(r and r["ok"] and wait_event(ev("url", "t1", url=ORIGIN + "/index.html?agent"), ma) is not None, "agent nav to loopback loads %s" % r)
    wait_event(ev("loading", "t1", loading="false"), ma)
    ma = mark()
    r = req("nav", "t1", url=ORIGIN + "/302cross", origin="agent")
    e = wait_event(ev("nav.blocked", "t1"), ma)
    check(e is not None and e["data"]["reason"] == "local-network" and e["data"]["redirect"] == "true",
          "agent 302 to another private host -> nav.blocked %s" % (e and e["data"]))
    check(not any("crossed" in h for h in hits), "the other private host got no request")
    for o in ("agent", "person"):
        r = req("nav", "t1", url="file://server/etc/hosts", origin=o)
        check(r and not r["ok"] and r["code"] == "blocked" and r["message"] == "scheme", "file://host blocked for %s %s" % (o, r))
        r = req("nav", "t1", url="http://169.254.169.254/", origin=o)
        check(r and not r["ok"] and r["code"] == "blocked" and r["message"] == "link-local", "169.254.169.254 blocked for %s %s" % (o, r))
    m1 = mark()
    r = req("nav", "t1", url=ORIGIN + "/index.html?person", origin="person")
    check(r and r["ok"], "person nav to loopback ok")
    check(wait_event(ev("url", "t1", url=ORIGIN + "/index.html?person"), m1) is not None, "person nav loaded (url event)")
    wait_event(ev("loading", "t1", loading="false"), m1)

    r, m = cdp("t1", "Runtime.evaluate", expression="1+1")
    check(m and m.get("result", {}).get("result", {}).get("value") == 2, "cdp Runtime.evaluate 1+1 = 2 %s" % m)
    r, m = cdp("t1", "Target.getTargets")
    check(m and "error" in m, "cdp outside allowlist refused %s" % m)
    md = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="confirm('sure?')")
    e = wait_event(ev("dialog", "t1"), md)
    check(m and m["result"]["result"].get("value") is False and e and e["data"]["type"] == "confirm" and e["data"]["action"] == "rejected",
          "JS confirm answered by the host (false) + dialog event %s" % (e and e["data"]))
    r = req("cdp", "t1", m="not json")
    check(r and not r["ok"] and r["code"] == "invalidRequest", "malformed cdp -> invalidRequest")
    # #537: `site` = the URL the daemon authorized; the committed main frame must still be on its origin.
    def cdp_site(site):
        r = req("cdp", "t1", m=json.dumps({"method": "Runtime.evaluate", "params": {"expression": "1"}}), site=site)
        return json.loads(r["result"]["m"]) if r and r.get("ok") else r
    st_s = req("stats")["result"]
    m = cdp_site(ORIGIN + "/other/path?q")
    check(m and "result" in m, "cdp with the page's own origin as site runs %s" % m)
    for bad in ("http://localhost:%d/" % PORT, "https://127.0.0.1:%d/" % PORT, "http://127.0.0.1:%d/" % (PORT + 1), "", "about:blank", "nope"):
        m = cdp_site(bad)
        check(m and m.get("error") == {"code": -32000, "message": "page not on the authorized site"}, "cdp with site %r refused %s" % (bad, m))
    st_s2 = req("stats")["result"]
    check(st_s2.get("cdp_rate_limited") == st_s.get("cdp_rate_limited"), "site refusals are not counted as rate limited")
    r = req("cdp", "t1", m=json.dumps({"method": "Runtime.evaluate", "params": {"expression": "1"}}), site="h" * 8193)
    check(r and not r["ok"] and r["code"] == "invalidRequest", "cdp site over 8192 bytes -> invalidRequest")
    # A cdp pipelined behind tab.create (no page yet) queues and is checked at dispatch: answered, never dropped.
    nid[0] += 1; cid = nid[0]; nid[0] += 1; qid = nid[0]
    s.sendall((json.dumps({"id": cid, "op": "tab.create", "args": {"id": "tS", "url": ORIGIN + "/index.html", "w": "400", "h": "300"}}) + "\n" +
               json.dumps({"id": qid, "op": "cdp", "tab": "tS", "args": {"m": json.dumps({"method": "Runtime.evaluate", "params": {"expression": "location.href"}}), "site": ORIGIN + "/index.html"}}) + "\n").encode())
    with cv: cv.wait_for(lambda: qid in replies, 15)
    r = replies.get(qid)
    m = json.loads(r["result"]["m"]) if r and r.get("ok") else None
    check(m is not None and ("result" in m or m.get("error", {}).get("message") == "page not on the authorized site"),
          "cdp queued behind tab.create answered %s" % (m or r))
    print("MEASURED cdp right after tab.create (no page yet):", m)
    req("tab.destroy", "tS")
    # A refused line that carries an id is answered (not left to time out).
    nid[0] += 1; bad = nid[0]
    s.sendall(('{"id":%d,"op":"nav","tab":"t1","args":{"url":1}}\n' % bad).encode())
    with cv: cv.wait_for(lambda: bad in replies, 5)
    r = replies.get(bad)
    check(r and not r["ok"] and r["code"] == "invalidRequest", "malformed line with id -> invalidRequest %s" % r)

    # CDP policy (#341): script-initiated file: navigation, drag files, clipboard commands, script size, audit, rate.
    st_a = req("stats")["result"]
    mf = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="location='file:///etc/hosts'; 1")
    e = wait_event(ev("nav.blocked", "t1"), mf, timeout=3)
    r2, m2 = cdp("t1", "Runtime.evaluate", expression="location.href")
    href = m2 and m2.get("result", {}).get("result", {}).get("value")
    with cv: file_url = any(x["event"] == "url" and x.get("tab") == "t1" and x["data"]["url"].startswith("file:") for x in allev[mf:])
    # Measured (CEF 156): Chromium refuses a web page's navigation to file: in the renderer ("Not allowed to load local
    # resource") before OnBeforeBrowse, so no nav.blocked arrives; either way the page must stay where it was.
    check((e is None or e["data"]["reason"] == "scheme") and not file_url and href and href.startswith("http://"),
          "evaluate location=file: never loads (nav.blocked %s, href %s)" % (e and e["data"], href))
    print("MEASURED evaluate location=file: nav.blocked event:", e is not None)
    # CEF answers a refused call from inside SendDevToolsMessage: the reply must not be lost to the call timeout.
    t0 = time.time()
    r, m = cdp("t1", "Input.dispatchMouseEvent")
    err_ = (m or {}).get("error", {})
    check(err_.get("code") == -32602 and time.time() - t0 < 3, "refused DevTools call answered at once %s (%.2fs)" % (m or r, time.time() - t0))
    r, m = cdp("t1", "Input.dispatchDragEvent", type="drop", x=1, y=1,
               data={"items": [], "files": ["/etc/passwd"], "dragOperationsMask": 1})
    check(m and m.get("error", {}).get("code") == -32601, "Input.dispatchDragEvent with files refused %s" % m)
    r, m = cdp("t1", "Input.dispatchKeyEvent", type="keyDown", key="v", commands=["paste"])
    check(m and m.get("error", {}).get("code") in (-32601, -32602) and "paste" in m["error"].get("message", ""),
          "Input.dispatchKeyEvent commands:[paste] refused %s" % m)
    # json.dumps keeps the lone surrogate as the escape \ud800 (not encodable in UTF-8).
    r, m = cdp("t1", "Runtime.evaluate", expression="'" + "a" * (100 << 10) + "\ud800'")
    check((m and m.get("error", {}).get("code") == -32602) or (r and not r["ok"] and r["code"] == "invalidRequest"),
          "100 KiB evaluate with a lone surrogate refused %s" % (m and str(m)[:120] or r))
    print("MEASURED lone-surrogate evaluate reply:", m and str(m)[:120] or r)
    r, m = cdp("t1", "Runtime.evaluate", expression="'" + "a" * (100 << 10) + "'")
    check(m and m.get("error", {}).get("code") == -32602, "100 KiB evaluate refused (-32602) %s" % (m and str(m)[:120]))
    log = open(errp).read()
    check("cdp.audit tab=t1 method=Runtime.evaluate" in log and "location='file" not in log
          and "aaaaaaaaaaaaaaaa" not in log, "audit line logged, script text never logged")
    # Raw nav / tab.create url over 8 KiB -> blocked malformed (before ClassifyUrl).
    long_url = ORIGIN + "/index.html?" + "a" * 9000
    r = req("nav", "t1", url=long_url)
    check(r and not r["ok"] and r["code"] == "blocked" and r["message"] == "malformed", "nav url > 8 KiB -> blocked malformed %s" % r)
    r = req("tab.create", id="tL", url=long_url)
    check(r and not r["ok"] and r["code"] == "blocked" and r["message"] == "malformed", "tab.create url > 8 KiB -> blocked malformed %s" % r)
    # Oversize non-cdp line (> 2 MiB): invalidRequest, the connection survives.
    nid[0] += 1; big = nid[0]
    s.sendall((json.dumps({"id": big, "op": "nav", "tab": "t1", "args": {"url": "x" * (2 << 20)}}) + "\n").encode())
    with cv: cv.wait_for(lambda: big in replies, 10)
    r = replies.get(big)
    check(r and not r["ok"] and r["code"] == "invalidRequest", "non-cdp line > 2 MiB -> invalidRequest %s" % r)
    r = req("hello")
    check(r and r["ok"], "connection survives the oversize line %s" % r)
    # Rate limit: 30 pipelined evaluates on a fresh tab (20 burst, 10/s) -> some -32000 "rate limited".
    mr = mark()
    r = req("tab.create", id="tR", url=ORIGIN + "/index.html")
    wait_event(ev("loading", "tR", loading="false"), mr)
    ids = []
    for _ in range(30):
        nid[0] += 1; ids.append(nid[0])
        m = {"id": nid[0], "op": "cdp", "tab": "tR", "args": {"m": json.dumps({"method": "Runtime.evaluate", "params": {"expression": "1"}})}}
        s.sendall((json.dumps(m) + "\n").encode())
    with cv: cv.wait_for(lambda: all(i in replies for i in ids), 15)
    codes = [json.loads(replies[i]["result"]["m"]).get("error", {}).get("code") if i in replies and replies[i]["ok"] else "missing" for i in ids]
    limited = codes.count(-32000)
    # 30 lines are written in one burst, far inside the 100 ms it takes to refill a token (10/s): 20 burst + at most a
    # token or two refilled while the host works through the pipeline. Measured 20 ran / 10 limited; allow +-2 for a
    # slow host rather than flake.
    check(18 <= codes.count(None) <= 22 and limited == 30 - codes.count(None), "30 rapid evaluates: %d rate limited, %d ran %s" % (limited, codes.count(None), codes))
    req("tab.destroy", "tR")
    st_b = req("stats")["result"]
    # Audited in this window: location (1) + href (1) + lone surrogate (0: parse error, not audited) + 100 KiB (1) = 3,
    # plus the 30 rate-limit calls; the paste/drag calls are not audited methods. Measured, exact.
    d_aud = int(st_b["cdp_audited"]) - int(st_a["cdp_audited"])
    check(d_aud == 33 and int(st_b["cdp_rate_limited"]) - int(st_a["cdp_rate_limited"]) == limited
          and "input_refused" in st_b, "stats cdp_audited/cdp_rate_limited/input_refused %s" % st_b)

    # Event rate limits: 50 alerts -> 5 dialog events + events.dropped{reason:rate}; 200 titles coalesce to the last.
    md = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="for (let i = 0; i < 50; i++) alert(i); 'done'")
    time.sleep(2.5)  # drop reports go out at most once a second per tab
    with cv:
        dialogs = [e for e in allev[md:] if e["event"] == "dialog" and e.get("tab") == "t1"]
        dropped = sum(int(e["data"]["count"]) for e in allev[md:] if e["event"] == "events.dropped" and e.get("tab") == "t1" and e["data"].get("reason") == "rate")
    check(3 <= len(dialogs) <= 6 and len(dialogs) + dropped == 50,
          "dialog flood rate-limited: %d dialog events + %d reported dropped = 50" % (len(dialogs), dropped))
    mt = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="for (let i = 0; i < 200; i++) document.title = 'spam ' + i; 1")
    last = wait_event(ev("title", "t1", title="spam 199"), mt, timeout=3)
    with cv: titles = [e for e in allev[mt:] if e["event"] == "title" and e.get("tab") == "t1"]
    check(last is not None and len(titles) <= 12, "title flood coalesced: %d events, last 'spam 199' %s" % (len(titles), last is not None))

    m2 = mark()
    r = req("nav", "t1", url=ORIGIN + "/index.html?events")
    e = wait_event(lambda e: e["event"] == "cdp" and e.get("tab") == "t1", m2)
    check(e is not None and json.loads(e["data"]["m"]).get("method", "").startswith("Page."), "cdp events forwarded after a cdp call %s" % (e and e["data"]["m"][:80]))
    wait_event(ev("loading", "t1", loading="false"), m2); time.sleep(0.3)

    wb = windows(); m3 = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="document.getElementById('popup').click()", userGesture=True)
    e = wait_event(ev("popup", "t1"), m3)
    check(e is not None and e["data"]["url"].endswith("/popup.html"), "popup -> popup event %s" % (e and e["data"]))
    time.sleep(1)
    check(windows() == wb, "no extra window for the popup (%d -> %d)" % (wb, windows()))

    m4 = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="document.getElementById('download').click()", userGesture=True)
    e = wait_event(ev("download.cancelled", "t1"), m4)
    check(e is not None and e["data"]["url"].endswith("/download.txt"), "download -> download.cancelled %s" % (e and e["data"]))

    m5 = mark()
    r = req("nav", "t1", url=ORIGIN + "/redirect.html")
    e = wait_event(ev("nav.blocked", "t1"), m5)
    check(e is not None and e["data"]["reason"] == "link-local", "page-initiated nav to link-local -> nav.blocked %s" % (e and e["data"]))
    m6 = mark()
    r = req("nav", "t1", url=ORIGIN + "/302")
    e = wait_event(ev("nav.blocked", "t1"), m6)
    check(e is not None and e["data"]["reason"] == "link-local" and e["data"]["redirect"] == "true", "HTTP 302 to link-local -> nav.blocked redirect %s" % (e and e["data"]))

    m7 = mark()
    req("nav", "t1", url=ORIGIN + "/index.html?input")
    wait_event(ev("loading", "t1", loading="false"), m7); time.sleep(0.3)
    def tool(*a): return [json.loads(l) for l in subprocess.run([TOOL, *map(str, a)], capture_output=True, text=True).stdout.splitlines()]
    st_i = req("stats")["result"]
    down, up = tool("click", 50, 50)
    r1 = req("input", "t1", **down)
    r2 = req("input", "t1", **up)
    check(r1["ok"] and r2["ok"], "mouse input replies ok %s %s" % (r1, r2))
    time.sleep(0.3)
    r, m = cdp("t1", "Runtime.evaluate", expression="window.__clicks()")
    check(m and m["result"]["result"].get("value") == 1, "described click is a trusted mousedown %s" % m)
    # Hover: a described move reaches the page as a trusted mousemove (#323; measured: a replayed NSEvent mouseMoved: never did).
    m_h = mark()
    r, m = cdp("t1", "Runtime.evaluate", expression="window.__mm = []; document.addEventListener('mousemove', e => e.isTrusted && __mm.push([e.clientX, e.clientY]), true); 1")
    rm = req("input", "t1", type="mouse", phase="move", x=30, y=172)
    time.sleep(0.3)
    r, m = cdp("t1", "Runtime.evaluate", expression="JSON.stringify(window.__mm)")
    check(rm["ok"] and m and m["result"]["result"].get("value") == "[[30,172]]", "described move is a trusted mousemove %s" % m)
    e = wait_event(ev("cursor", "t1", type="2"), m_h)
    check(e is not None, "hover over a link -> cursor hand (2)")
    # Move mods map to CEF EVENTFLAG_* (shift = 1).
    r, m = cdp("t1", "Runtime.evaluate", expression="window.__ms = []; document.addEventListener('mousemove', e => e.isTrusted && __ms.push(e.shiftKey), true); 1")
    rm = req("input", "t1", type="mouse", phase="move", x=32, y=174, mods=1)
    time.sleep(0.3)
    r, m = cdp("t1", "Runtime.evaluate", expression="JSON.stringify(window.__ms)")
    check(rm["ok"] and m and m["result"]["result"].get("value") == "[true]", "shift move -> e.shiftKey %s" % m)
    # Typing: a focused text field gets trusted keydowns + the inserted text (the key's recorded `insert` call).
    r, m = cdp("t1", "Runtime.evaluate", expression="(() => { window.__keys = []; window.__wheel = []; const t = document.createElement('input');"
        " t.id = 'field'; t.style = 'position:absolute;left:0;top:300px'; document.body.append(t);"
        " addEventListener('keydown', e => e.isTrusted && __keys.push(e.key));"
        " addEventListener('wheel', e => e.isTrusted && __wheel.push([e.clientX, e.clientY, e.deltaY]), {passive: true});"
        " t.focus(); return 1; })()")
    req("input", "t1", type="focus", on="true")
    keys_ok = all(req("input", "t1", **k)["ok"] for k in tool("key", "hi"))
    time.sleep(0.3)
    r, m = cdp("t1", "Runtime.evaluate", expression="JSON.stringify([__keys, document.getElementById('field').value])")
    got = m and m["result"]["result"].get("value")
    check(keys_ok and got == json.dumps([["h", "i"], "hi"], separators=(",", ":")), "described keys reach the page (trusted keydown + text) %s" % got)
    # An unused command key goes back to the viewer as a description.
    mk = mark()
    req("input", "t1", type="key", phase="down", code=0x28, chars="k", charsIgnoring="k", mods=8)
    req("input", "t1", type="key", phase="up", code=0x28, chars="k", charsIgnoring="k", mods=8)
    e = wait_event(ev("key.unhandled", "t1"), mk, timeout=3)
    check(e is not None and e["data"] == {"code": "40", "chars": "k", "mods": "8"}, "unused cmd-K -> key.unhandled{code,chars,mods} %s" % (e and e["data"]))
    # Modifier keys alone (#373): a flagsChanged per press/release -> trusted keydown/keyup with key, code and modifier
    # state, as stock Chromium; never a key.unhandled (not even ⌘).
    r, m = cdp("t1", "Runtime.evaluate", expression="(() => { window.__mods = [];"
        " for (const t of ['keydown', 'keyup']) addEventListener(t, e => e.isTrusted && __mods.push([e.type[3], e.code, e.key,"
        " e.getModifierState('CapsLock'), e.location, e.keyCode]));"
        " return 1; })()")
    mk = mark()
    presses = [(0x38, 1), (0x3A, 4), (0x37, 8), (0x3B, 2), (0x3D, 4), (0x36, 8), (0x3C, 1), (0x3E, 2), (0x39, 16)]
    mods_ok = all(req("input", "t1", type="key", phase=ph, code=code, mods=bit if ph == "down" else 0)["ok"]
                  for code, bit in presses for ph in ("down", "up"))
    time.sleep(0.3)
    r, m = cdp("t1", "Runtime.evaluate", expression="JSON.stringify(__mods)")
    got = json.loads(m["result"]["result"]["value"]) if m else None
    print("MEASURED modifier-only keys [phase, code, key, CapsLock, location, keyCode]:", got)
    LOCAL_MODIFIER_KEYS[:] = got or []
    check(mods_ok and got is not None and [g[:5] for g in got] == MODIFIER_WANT,
          "modifier keys alone -> keydown/keyup per key (left/right location, Caps Lock) %s" % got)
    check(wait_event(ev("key.unhandled", "t1"), mk, timeout=1) is None, "modifier keys never come back as key.unhandled")
    # Window moved off the screen origin first: the scroll event must carry the tab window (pane x,y), not screen space.
    req("geometry", "t1", w=801, h=601, x=200, y=150)
    (sc,) = tool("scroll", 60, 70, -30)
    r = req("input", "t1", **sc)
    time.sleep(0.3)
    req("input", "t1", type="scroll", x=60, y=70, dx=0, dy=0, precise="true", phase="end")  # close the gesture
    req("geometry", "t1", w=801, h=601, x=0, y=0)
    r2, m = cdp("t1", "Runtime.evaluate", expression="JSON.stringify(__wheel)")
    wheel = json.loads(m["result"]["result"]["value"]) if m else []
    print("MEASURED scroll wheel events:", wheel)
    check(r["ok"] and len(wheel) >= 1 and wheel[0][0] == 60 and wheel[0][1] == 70 and wheel[0][2] > 0,
          "described precise scroll reaches the page at pane x,y (trusted wheel, down) %s %s" % (r, wheel))
    # Rubber band (#345): a fling into the page end bounces only if the scroll events carry a timestamp (CGEvent
    # timestamp 0 = no velocity = amplitude 0). Frames are captured from a second thread while a phased gesture
    # starting 300 px above the bottom is followed by momentum events totalling ~2400 px past the end; the stripes
    # shift (overscroll gutter at the bottom, device px) in at least one frame.
    m_rb = mark()
    req("tab.create", id="rb", url=ORIGIN + "/tall.html", w=400, h=600)
    check(wait_event(ev("loading", "rb", loading="false"), m_rb, timeout=15) is not None, "tall page loaded")
    req("input", "rb", type="focus", on="true")
    def rb_js(expr):
        r, m = cdp("rb", "Runtime.evaluate", expression=expr, returnByValue=True)
        return m and m.get("result", {}).get("result", {}).get("value")
    def rb_scroll(**a): return req("input", "rb", type="scroll", x=200, y=300, dx=0, precise="true", **a)
    def fling():
        rb_js("scrollTo(0, document.documentElement.scrollHeight), 1"); time.sleep(0.8)
        rb_js("scrollTo(0, document.documentElement.scrollHeight - innerHeight - 300), 1"); time.sleep(0.5)
        shots, rb_stop = [], threading.Event()
        def rb_shooter():  # paused between shots: back to back captures delay the input events
            while not rb_stop.is_set():
                r, m = cdp("rb", "Page.captureScreenshot", format="png")
                if m and "result" in m: shots.append(m["result"]["data"])
                time.sleep(0.03)
        rb_th = threading.Thread(target=rb_shooter); rb_th.start()
        rb_scroll(phase="begin", dy=-10)
        for i in range(5): rb_scroll(phase="change", dy=-30); pace(0.016)
        rb_scroll(phase="end", dy=0)
        for i in range(40): rb_scroll(momentum="begin" if i == 0 else "change", dy=-(80 - 2 * i)); pace(0.016)
        rb_scroll(momentum="end", dy=0)
        time.sleep(1.0); rb_stop.set(); rb_th.join()
        gutters = []
        for data in shots:
            im = Image.open(io.BytesIO(base64.b64decode(data))).convert("RGB")
            ys = [y for y in range(im.size[1]) if im.getpixel((20, y)) != (255, 255, 255)]
            gutters.append(im.size[1] - 1 - max(ys) if ys else im.size[1])
        print("MEASURED rubber-band gutters (device px):", gutters)
        return gutters
    # The screenshots sample a transient, so a loaded machine can miss it: up to 3 flings. Without timestamps none bounces.
    for attempt in range(3):
        gutters = fling()
        if max(gutters, default=0) > 0: break
    check(len(gutters) >= 5 and max(gutters) > 0, "fling past the page end bounces: stripes shift in >= 1 frame (%d frames, max %s, fling %d)" % (len(gutters), max(gutters, default=None), attempt + 1))
    req("tab.destroy", "rb")
    refusals = [("type=event (raw bytes gone)", dict(type="event", d="AAAA", x=1, y=1)),
                ("type absent", dict(phase="down", x=1, y=1)),
                ("type=magnify missing phase/magnification", dict(type="magnify", x=1, y=1)),
                ("type=flagsChanged", dict(type="flagsChanged", code=0x38)),
                ("Fn key code 0x3F", dict(type="key", phase="down", code=0x3F)),
                ("modifier down without its bit", dict(type="key", phase="down", code=0x36, mods=1)),
                ("mouse x NaN", dict(type="mouse", phase="down", x="NaN", y=1)),
                ("mouse unknown arg", dict(type="mouse", phase="down", x=1, y=1, d="AAAA")),
                ("scroll dy Infinity", dict(type="scroll", x=1, y=1, dy="Infinity"))]
    for what, a in refusals:
        r = req("input", "t1", **a)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "input %s -> invalidRequest %s" % (what, r))
    st_j = req("stats")["result"]
    check(int(st_j["input_refused"]) - int(st_i["input_refused"]) == len(refusals),
          "stats input_refused counts each refusal (%s -> %s)" % (st_i["input_refused"], st_j["input_refused"]))

    # Trackpad pinch (#345): described magnify -> host-built NSEventTypeMagnify -> magnifyWithEvent: zooms the visual
    # viewport (pinch-zoom, not page zoom). A spaced gesture (begin, 10 x 0.05 changes 16 ms apart, end) at the page
    # centre raises visualViewport.scale; malformed magnify is refused with the scale unchanged; a cancelled gesture
    # leaves the host working (scroll after it still lands).
    m_pz = mark()
    req("tab.create", id="pz", url=ORIGIN + "/tall.html", w=400, h=600)
    check(wait_event(ev("loading", "pz", loading="false"), m_pz, timeout=15) is not None, "pinch page loaded")
    req("input", "pz", type="focus", on="true")
    def pz_js(expr):
        r, m = cdp("pz", "Runtime.evaluate", expression=expr, returnByValue=True)
        return m and m.get("result", {}).get("result", {}).get("value")
    def pz_mag(phase, mag, **a): return req("input", "pz", type="magnify", phase=phase, x=200, y=300, magnification=mag, **a)
    def pz_scale(): return pz_js("visualViewport.scale")
    def pz_gesture(steps, mag, gap):
        rs = [pz_mag("begin", 0)]
        for i in range(steps):
            rs.append(pz_mag("change", mag))
            if gap: time.sleep(gap)
        rs.append(pz_mag("end", 0)); time.sleep(0.6)
        return rs
    sc0 = pz_scale()
    rs = pz_gesture(10, 0.05, 0.016)
    sc1 = pz_scale()
    print("MEASURED pinch: scale %s -> %s after a spaced 10 x 0.05 gesture" % (sc0, sc1))
    check(all(r and r["ok"] for r in rs), "magnify begin/change/end accepted (read-back guard passed) %s" % [r for r in rs if not (r and r["ok"])][:2])
    check(sc0 == 1 and isinstance(sc1, (int, float)) and sc1 > 1.05, "spaced pinch raises visualViewport.scale above 1.05 (%s -> %s)" % (sc0, sc1))
    for what, a in [("bad phase", dict(phase="began", magnification="0.1")), ("magnification 11", dict(phase="change", magnification="11")),
                    ("magnification -1 (zero factor)", dict(phase="change", magnification="-1")),
                    ("magnification -10", dict(phase="change", magnification="-10")),
                    ("magnification NaN", dict(phase="change", magnification="NaN")), ("magnification exponent", dict(phase="change", magnification="1e-1")),
                    ("no magnification", dict(phase="change")), ("no phase", dict(magnification="0.1")),
                    ("unknown arg", dict(phase="change", magnification="0.1", dx="1"))]:
        r = req("input", "pz", type="magnify", x=200, y=300, **a)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "magnify %s -> invalidRequest %s" % (what, r))
    time.sleep(0.3); sc2 = pz_scale()
    check(sc2 == sc1, "refused magnify leaves the scale unchanged (%s -> %s)" % (sc1, sc2))
    # The host only delivers an event that reads back with the asked type, phase and magnification (float32 field):
    # values that are not exact in float32 must still pass that guard.
    rs = [pz_mag("begin", 0), pz_mag("change", "0.0123456789"), pz_mag("change", "-0.0333333333"), pz_mag("end", 0)]
    check(all(r and r["ok"] for r in rs), "magnify with non-float32-exact values passes the read-back guard %s" % rs)
    rs = [pz_mag("begin", 0), pz_mag("change", 0.05), pz_mag("cancel", 0)]
    check(all(r and r["ok"] for r in rs), "magnify begin/change/cancel accepted %s" % rs)
    time.sleep(0.4)
    pz_js("addEventListener('wheel', () => { window.__wheels = (window.__wheels || 0) + 1 }), 1")
    r = req("input", "pz", type="scroll", x=200, y=300, dx=0, dy=-40, precise="true", phase="begin")
    req("input", "pz", type="scroll", x=200, y=300, dx=0, dy=0, precise="true", phase="end")
    time.sleep(0.4)
    check(r and r["ok"] and (pz_js("window.__wheels || 0") or 0) >= 1 and req("hello")["ok"],
          "after a cancelled pinch the host lives and a scroll still lands (wheels %s)" % pz_js("window.__wheels || 0"))
    # Informational: shrink back (clamped at the minimum scale 1), then the same 10 changes with no spacing.
    pz_gesture(5, -0.5, 0.016); sc3 = pz_scale()
    pz_gesture(10, 0.05, 0); sc4 = pz_scale()
    print("MEASURED pinch: shrink back -> %s; unspaced 10 x 0.05 burst -> %s" % (sc3, sc4))
    req("tab.destroy", "pz")
    # Pinch anchor (#345): the zoom must anchor at the pointer's x as well as y. No viewer is attached, so the tab window
    # sits parked off the screen origin (`ParkedFrame`), which is the case that broke: a bare magnify NSEvent (no
    # PBHWindowedEvent) has its screen-space locationInWindow read as window space and anchors at the far right edge.
    # Pinch at 0.7*W then 0.1*W (y mid) on fresh tabs; scroll is 0 so the anchor in page coords = pane x and
    # visualViewport.pageLeft ~= ax*(1-1/s). Right check: +-0.05*W around that; it guards the regression on its own (old
    # far-right anchor = W*(1-1/s), 0.3*W*(1-1/s) ~ 0.13*W away at the measured s 1.77; measured 122 vs 121.9). Left
    # check: 0 <= pageLeft <= expected + 0.05*W (measured 0, not 17.4: Chromium lands at the left edge there), the old
    # anchor (~0.44*W) fails it too.
    for frac in (0.7, 0.1):
        m_pa = mark()
        req("tab.create", id="pa", url=ORIGIN + "/tall.html", w=400, h=600)
        check(wait_event(ev("loading", "pa", loading="false"), m_pa, timeout=15) is not None, "anchor page loaded (%s)" % frac)
        req("input", "pa", type="focus", on="true")
        time.sleep(0.3)
        def pa_js(expr):
            r, m = cdp("pa", "Runtime.evaluate", expression=expr, returnByValue=True)
            return m and m.get("result", {}).get("result", {}).get("value")
        W = pa_js("document.documentElement.clientWidth") or 400
        ax = frac * W
        def pa_mag(phase, mag): return req("input", "pa", type="magnify", phase=phase, x=ax, y=300, magnification=mag)
        pa_mag("begin", 0)
        for _ in range(10):
            pa_mag("change", 0.1); time.sleep(0.016)
        pa_mag("end", 0); time.sleep(0.6)
        s_, pl, vw = pa_js("visualViewport.scale"), pa_js("visualViewport.pageLeft"), pa_js("visualViewport.width")
        print("MEASURED pinch anchor at %.0f%% (x=%s of %s): scale %s pageLeft %s visual width %s" % (frac * 100, ax, W, s_, pl, vw))
        zoomed = isinstance(s_, (int, float)) and s_ > 1.05 and isinstance(pl, (int, float))
        check(zoomed, "anchor pinch zoomed (%s, %s)" % (s_, pl))
        if zoomed:
            want = ax * (1 - 1 / s_)
            if frac > 0.5:
                check(abs(pl - want) <= 0.05 * W, "pinch at 70%% of the width anchors at the pointer x: pageLeft %.1f ~ %.1f (+-%.0f)"
                      % (pl, want, 0.05 * W))
            else:
                check(0 <= pl <= want + 0.05 * W, "pinch at 10%% of the width anchors near the left edge: 0 <= pageLeft %.1f <= %.1f"
                      % (pl, want + 0.05 * W))
        req("tab.destroy", "pa")
    # Hostile phase sequences (#345): the host replays whatever phase order the owner sends; Chromium must survive each.
    # After every sequence: hello ok, no tab.crashed for the tab, a scroll still reaches the page, and
    # visualViewport.scale is a finite number >= 1 (Chromium's minimum).
    m_hp = mark()
    req("tab.create", id="hp", url=ORIGIN + "/tall.html", w=400, h=600)
    check(wait_event(ev("loading", "hp", loading="false"), m_hp, timeout=15) is not None, "hostile pinch page loaded")
    req("input", "hp", type="focus", on="true")
    def hp_js(expr):
        r, m = cdp("hp", "Runtime.evaluate", expression=expr, returnByValue=True)
        return m and m.get("result", {}).get("result", {}).get("value")
    hp_js("addEventListener('wheel', () => { window.__wheels = (window.__wheels || 0) + 1 }), 1")
    def hp_mag(phase, mag): return req("input", "hp", type="magnify", phase=phase, x=200, y=300, magnification=mag)
    sequences = [("change without begin", [("change", 0.1)]),
                 ("end without begin", [("end", 0)]),
                 ("begin twice", [("begin", 0), ("begin", 0), ("change", 0.1), ("end", 0)]),
                 ("20 x +10 then end", [("begin", 0)] + [("change", 10)] * 20 + [("end", 0)]),
                 ("20 x -0.99 then end", [("begin", 0)] + [("change", -0.99)] * 20 + [("end", 0)]),
                 ("cancel without begin", [("cancel", 0)])]
    for what, seq in sequences:
        rs = [hp_mag(ph, mg) for ph, mg in seq]
        time.sleep(0.5)
        before = hp_js("window.__wheels || 0") or 0
        req("input", "hp", type="scroll", x=200, y=300, dx=0, dy=-40, precise="true", phase="begin")
        req("input", "hp", type="scroll", x=200, y=300, dx=0, dy=0, precise="true", phase="end")
        time.sleep(0.4)
        after = hp_js("window.__wheels || 0") or 0
        sc = hp_js("visualViewport.scale")
        crashed = wait_event(ev("tab.crashed", "hp"), m_hp, timeout=0) is not None
        ok = (all(r and r["ok"] for r in rs) and req("hello")["ok"] and not crashed and after > before
              and isinstance(sc, (int, float)) and math.isfinite(sc) and sc >= 1)
        check(ok, "magnify %s: accepted, hello ok, no tab.crashed, scroll lands, scale finite >= 1 (%s, wheels %s -> %s, scale %s)"
              % (what, [r for r in rs if not (r and r["ok"])][:2], before, after, sc))
    req("tab.destroy", "hp")

    # Remote input (#317): `remoteinput` = a remote viewer's input as CDP Input.* (fractions of the pane -> CSS px),
    # person origin. Everything here is observed through title events and copy replies, never a cdp op on "ri" (any cdp
    # op would flip its origin to agent).
    r = req("tab.create", id="ri0", url=ORIGIN + "/index.html", w=800, h=600)
    # Pipelined right after create. Measured (CEF 156): the browser + DevTools channel already exist when tab.create
    # replies (OnAfterCreated runs inside CreateBrowser), so this copy runs on the initial page (ok, ""); the
    # no-browser refusal ("tab has no page yet") is not reachable from the socket. Either way: answered, never hung.
    r0 = req("remoteinput", "ri0", type="copy")
    check(r and r["ok"] and r0 and ((r0["ok"] and r0["result"].get("text") == "") or r0.get("code") == "invalidRequest"),
          "remoteinput right after tab.create answered (ok empty or invalidRequest) %s" % r0)
    print("MEASURED remoteinput copy pipelined after tab.create:", r0)
    req("tab.destroy", "ri0")
    r = req("remoteinput", "ri0", type="copy")
    check(r and not r["ok"] and r["code"] == "unknownTab", "remoteinput on a destroyed tab -> unknownTab %s" % r)
    r = req("remoteinput", "nope", type="copy")
    check(r and not r["ok"] and r["code"] == "unknownTab", "remoteinput on an unknown tab -> unknownTab %s" % r)
    m_ri = mark()
    req("tab.create", id="ri", url=ORIGIN + "/index.html?remote", w=800, h=600)
    check(wait_event(ev("loading", "ri", loading="false"), m_ri, timeout=15) is not None, "remote input page loaded")
    def ri(**a): return req("remoteinput", "ri", **a)
    def ri_click(x, y):
        return [ri(type="mouse", phase=ph, button="left", x=x, y=y, clicks=1, mods=0) for ph in ("down", "up")]
    def ri_key(vk, code, key, text="", mods=0, commands=""):
        return [ri(type="key", phase=ph, vk=vk, code=code, key=key, text=text if ph == "down" else "", mods=mods, commands=commands if ph == "down" else "")
                for ph in ("down", "up")]
    def ri_title(title, since, timeout=5): return wait_event(ev("title", "ri", title=title), since, timeout=timeout)
    def ri_copy(kind="copy"):
        r = ri(type=kind)
        return r["result"].get("text") if r and r["ok"] else r
    time.sleep(0.3)
    mk = mark()
    rs = ri_click("0.1", "0.1") + [ri(type="mouse", phase="move", button="none", x="0.2", y="0.2", clicks=0, mods=0)]
    check(all(r and r["ok"] for r in rs) and ri_title("clicks 1", mk) is not None,
          "remote click -> trusted mousedown (title clicks 1) %s" % [r for r in rs if not (r and r["ok"])][:2])
    # #1228: a remote viewer's middle click on a link (#popup, CSS ~40,165 in #links) = a background popup, the page stays.
    mk = mark()
    for ph in ("down", "up"): ri(type="mouse", phase=ph, button="middle", x="0.05", y="0.275", clicks=1, mods=0)
    e = wait_event(ev("popup", "ri"), mk)
    check(e is not None and e["data"]["url"].endswith("/popup.html") and e["data"].get("background") == "true" and e["data"].get("origin") == "person"
          and wait_event(lambda x: x["event"] == "url" and x.get("tab") == "ri", mk, 0.5) is None,
          "remote middle click on a link -> background person popup, page stays %s" % (e and e["data"]))
    # Focus #field (top 400 px, 30 high; pane 800x600) with a remote click, type, select all (command), copy.
    mk = mark()
    ri_click("0.1", "0.6917")
    r = ri(type="text", text="hello remote")
    check(r and r["ok"] and ri_title("len 12", mk) is not None, "remote text into the focused field (title len 12) %s" % r)
    rs = ri_key(65, "KeyA", "a", mods=8, commands="selectAll")
    got = ri_copy()
    check(all(r and r["ok"] for r in rs) and got == "hello remote", "selectAll command + copy on the field -> typed text (%r)" % got)
    mk = mark()
    got = ri_copy("cut")
    check(got == "hello remote" and ri_title("len 0", mk) is not None, "cut returns the selection and empties the field (%r)" % got)
    check(ri_copy() == "", "copy after cut: nothing selected -> empty")
    rs = ri_key(66, "KeyB", "b", text="b")
    r = ri(type="compose", text="ab", start=1, end=2)
    check(all(r_ and r_["ok"] for r_ in rs) and r and r["ok"], "remote key with text + compose accepted %s" % (rs + [r]))
    r = ri(type="text", text="x" * (16 << 10))
    check(r and r["ok"], "16 KiB text accepted %s" % (r and r.get("code")))
    # Password field: copy reads "" even with the whole value selected.
    ri_click("0.1", "0.775")
    ri(type="text", text="secret")
    ri_key(65, "KeyA", "a", mods=8, commands="selectAll")
    got = ri_copy()
    check(got == "", "copy on a password field -> empty (%r)" % got)
    check(ri_copy("cut") == "", "cut on a password field -> empty")
    # No focused field: page selection (getSelection), then none.
    ri_click("0.9", "0.9")  # blank body: focus leaves the fields
    ri_key(65, "KeyA", "a", mods=8, commands="selectAll")
    got = ri_copy()
    check(isinstance(got, str) and "click target" in got and "secret" not in got, "selectAll + copy without a field reads the page selection (%r)" % (got or "")[:60])
    ri_click("0.9", "0.9")  # collapses the selection
    got = ri_copy()
    check(got == "", "copy with no selection -> empty (%r)" % got)
    r = ri(type="wheel", x="0.5", y="0.5", dx="0", dy="0.1", mods=0)
    check(r and r["ok"], "remote wheel accepted %s" % r)
    # Malformed / hostile: each invalidRequest + one stats input_refused.
    st_a = req("stats")["result"]
    base_m = dict(type="mouse", phase="down", button="left", x="0.1", y="0.1", clicks=1, mods=0)
    bad = [("x=2", dict(base_m, x="2")), ("type=drag", dict(base_m, type="drag")), ("missing mods", {k: v for k, v in base_m.items() if k != "mods"}),
           ("extra key", dict(base_m, origin="person")), ("x=nan", dict(base_m, x="nan")), ("drag phase", dict(base_m, phase="drag")),
           ("clicks 1.5", dict(base_m, clicks="1.5")), ("command copy", dict(type="key", phase="down", vk=67, code="KeyC", key="c", text="", mods=8, commands="copy")),
           ("command paste", dict(type="key", phase="down", vk=86, code="KeyV", key="v", text="", mods=8, commands="paste")),
           ("text 16 KiB + 1", dict(type="text", text="x" * ((16 << 10) + 1))), ("wheel dy 11", dict(type="wheel", x=0, y=0, dx=0, dy=11, mods=0)),
           ("copy with x", dict(type="copy", x=1)), ("no type", dict(x=0))]
    for what, a in bad:
        r = req("remoteinput", "ri", **a)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "remoteinput %s -> invalidRequest %s" % (what, r))
    st_b = req("stats")["result"]
    check(int(st_b["input_refused"]) - int(st_a["input_refused"]) == len(bad),
          "stats input_refused +1 per refused remoteinput (%s -> %s)" % (st_a["input_refused"], st_b["input_refused"]))
    # Page zoom 1 (factor 1.2): #field (CSS 400...430) is drawn at 480...516 pt of the 600 pt pane, so fraction 0.83 hits
    # it only with the zoom mapping (unmapped: CSS 498 = blank body, the cut would read the page selection or "").
    req("zoom", "ri", level=1)
    time.sleep(0.6)
    ri_click("0.9", "0.9")
    ri_click("0.1", "0.83")
    ri_key(65, "KeyA", "a", mods=8, commands="selectAll")
    mk = mark()
    got = ri_copy("cut")
    check(isinstance(got, str) and got != "" and "click target" not in got and ri_title("len 0", mk) is not None,
          "zoom level 1: fraction 0.83 maps to CSS 415 = the field (cut %r)" % (got or "")[:20])
    req("zoom", "ri", level=0)  # zoom is per origin: later loopback tabs expect level 0
    time.sleep(0.3)
    # Origin untouched: no cdp events forwarded for ri, and a reload keeping the tab origin still loads (agent = blocked).
    check(not any(e["event"] == "cdp" and e.get("tab") == "ri" for e in allev[m_ri:]), "remoteinput forwards no cdp events (cdpEvents untouched)")
    m_rl = mark()
    r = req("reload", "ri")
    loaded = wait_event(ev("loading", "ri", loading="false"), m_rl, timeout=10)
    blocked = wait_event(ev("nav.blocked", "ri"), m_rl, timeout=0.5)
    check(r and r["ok"] and loaded is not None and blocked is None, "tab origin stays person after remote input: loopback reload loads (blocked %s)" % blocked)
    # Modifier keys alone (#545): rawKeyDown/keyUp with the left/right location, as the local view (#373). After the origin
    # checks: the cdp reads here make ri agent-driven.
    r, m = cdp("ri", "Runtime.evaluate", expression="(() => { window.__mods = [];"
        " for (const t of ['keydown', 'keyup']) addEventListener(t, e => e.isTrusted && __mods.push([e.type[3], e.code, e.key,"
        " e.getModifierState('CapsLock'), e.location, e.keyCode]));"
        " return 1; })()")
    wire = {"Shift": 1, "Control": 2, "Alt": 4, "Meta": 8}
    rs = [ri(type="key", phase=ph, vk=vk, code=code, key=key, text="", mods=wire[key] if ph == "down" else 0, commands="")
          for code, key, vk in MODIFIER_PRESSES for ph in ("down", "up")]
    rs += [ri(type="key", phase=ph, vk=20, code="CapsLock", key="CapsLock", text="", mods=0, commands="") for ph in ("down", "up")]
    time.sleep(0.3)
    r, m = cdp("ri", "Runtime.evaluate", expression="JSON.stringify(__mods)")
    got = json.loads(m["result"]["result"]["value"]) if m else None
    print("MEASURED remote modifier-only keys [phase, code, key, CapsLock, location, keyCode]:", got)
    # Known gap (measured): CDP `modifiers` has no Caps Lock bit, so the page reads getModifierState('CapsLock') false on
    # the remote Caps Lock down (the key events themselves arrive; typed text comes from the viewer's Mac).
    def no_caps(rows): return [row[:3] + [False] + row[4:] for row in rows]
    check(all(r_ and r_["ok"] for r_ in rs) and got is not None and [g[:5] for g in got] == no_caps(MODIFIER_WANT),
          "remote modifier keys alone -> keydown/keyup per key (left/right location; Caps Lock state not carried) %s" % got)
    if LOCAL_MODIFIER_KEYS:
        check(got == no_caps(LOCAL_MODIFIER_KEYS),
              "remote modifier keys read as the local ones, keyCode included (local %s)" % LOCAL_MODIFIER_KEYS)
    for what, a in [("text", dict(text="a")), ("commands", dict(commands="selectAll")), ("another key name", dict(key="a")),
                    ("phase char", dict(phase="char"))]:
        r = ri(**dict(dict(type="key", phase="down", vk=16, code="ShiftLeft", key="Shift", text="", mods=1, commands=""), **a))
        check(r and not r["ok"] and r["code"] == "invalidRequest", "remote ShiftLeft with %s -> invalidRequest %s" % (what, r))
    req("tab.destroy", "ri")
    remote_keys()  # editing keys + commands (Task 9b), own tab: its cdp reads make that tab agent-driven
    # Selection reply cap: 1.2M chars of page text -> exactly 1 MiB back.
    m_rb = mark()
    req("tab.create", id="rb", url=ORIGIN + "/index.html?remote&big", w=800, h=600)
    check(wait_event(ev("loading", "rb", loading="false"), m_rb, timeout=15) is not None, "big selection page loaded")
    time.sleep(0.3)
    req("remoteinput", "rb", type="mouse", phase="down", button="left", x="0.9", y="0.9", clicks=1, mods=0)
    req("remoteinput", "rb", type="mouse", phase="up", button="left", x="0.9", y="0.9", clicks=1, mods=0)
    for ph in ("down", "up"):
        req("remoteinput", "rb", type="key", phase=ph, vk=65, code="KeyA", key="a", text="", mods=8, commands="selectAll" if ph == "down" else "")
    r = req("remoteinput", "rb", type="copy", timeout=30)
    n = len(r["result"].get("text", "")) if r and r["ok"] else -1
    check(n == 1 << 20, "copy of a 1.2M-char selection is capped at 1 MiB (%d)" % n)
    # Cut over 1 MiB: returns "" and deletes nothing (the page text selection and a >1 MiB field both stay intact).
    r = req("remoteinput", "rb", type="cut", timeout=30)
    check(r and r["ok"] and r["result"].get("text", "x") == "", "cut of a 1.2M-char page selection returns '' %s" % (r and r.get("result") and len(r["result"].get("text", "?"))))
    rc, mc = cdp("rb", "Runtime.evaluate", expression="document.body.lastElementChild.textContent.length + ',' + String(getSelection()).length")
    print("MEASURED big page after cut:", mc and mc["result"]["result"].get("value"))
    check(mc and mc["result"]["result"].get("value") and mc["result"]["result"].get("value").startswith("1200000,"), "oversize cut left the page text and selection intact")
    cdp("rb", "Runtime.evaluate", expression="(()=>{const f=document.createElement('textarea');f.id='bigf';f.value='y'.repeat(1200000);document.body.append(f);f.focus();f.select();})()")
    r = req("remoteinput", "rb", type="cut", timeout=30)
    rc, mc = cdp("rb", "Runtime.evaluate", expression="document.getElementById('bigf').value.length")
    check(r and r["ok"] and r["result"].get("text", "x") == "" and mc and mc["result"]["result"].get("value") == 1200000,
          "cut from a >1 MiB field returns '' and leaves the field intact (%s)" % (mc and mc["result"]["result"].get("value")))
    # Lone surrogate in page text: copy stays well-formed (toWellFormed -> U+FFFD).
    cdp("rb", "Runtime.evaluate", expression="(()=>{document.activeElement.blur();const d=document.createElement('div');d.id='sur';d.textContent='a\\ud800b';document.body.append(d);getSelection().selectAllChildren(d);})()")
    rc, mc = cdp("rb", "Runtime.evaluate", expression="document.activeElement.tagName + ' ' + String(getSelection()).length + ' ' + String(getSelection()).charCodeAt(1)")
    print("MEASURED state before surrogate copy:", mc and mc["result"]["result"])
    r = req("remoteinput", "rb", type="copy")
    print("MEASURED copy of 'a\\ud800b':", r and r.get("result"))
    check(r and r["ok"] and r["result"].get("text") == "a\ufffdb", "copy of page text with a lone surrogate -> well-formed 'a\\ufffdb' %s" % (r and r.get("result")))
    req("tab.destroy", "rb")
    # Appearance: `appearance{scheme}` = the person's per-tab light/dark override (Emulation.setEmulatedMedia over the tab's
    # own DevTools channel), never `cdp`: the tab stays person origin (a loopback reload still loads, no cdp events).
    m_ap = mark()
    req("tab.create", id="ap", url=ORIGIN + "/index.html", w=800, h=600)
    check(wait_event(ev("loading", "ap", loading="false"), m_ap, timeout=15) is not None, "appearance page loaded")
    r = req("appearance", "ap", scheme="dark")
    check(r and r["ok"], "appearance dark ok %s" % r)
    m_rl = mark()
    r = req("reload", "ap")
    loaded = wait_event(ev("loading", "ap", loading="false"), m_rl, timeout=10)
    blocked = wait_event(ev("nav.blocked", "ap"), m_rl, timeout=0.5)
    check(r and r["ok"] and loaded is not None and blocked is None and not any(e["event"] == "cdp" and e.get("tab") == "ap" for e in allev[m_ap:]),
          "appearance leaves the tab person origin (loopback reload loads, no cdp events; blocked %s)" % blocked)
    dark = "matchMedia('(prefers-color-scheme: dark)').matches"
    rc, mc = cdp("ap", "Runtime.evaluate", expression=dark, returnByValue=True)
    check(mc and mc["result"]["result"].get("value") is True, "appearance dark: prefers-color-scheme dark matches (%s)" % (mc and mc["result"]["result"]))
    r = req("appearance", "ap", scheme="light")
    rc, mc = cdp("ap", "Runtime.evaluate", expression=dark, returnByValue=True)
    check(r and r["ok"] and mc and mc["result"]["result"].get("value") is False, "appearance light: dark does not match")
    r = req("appearance", "ap", scheme="")
    check(r and r["ok"], "appearance '' (clear) ok %s" % r)
    for bad in ({"scheme": "auto"}, {"scheme": "Dark"}, {}, {"scheme": "dark", "x": "1"}):
        r = req("appearance", "ap", **bad)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "appearance %s -> invalidRequest" % bad)
    r = req("appearance", "nope", scheme="dark")
    check(r and not r["ok"] and r["code"] == "unknownTab", "appearance on an unknown tab -> unknownTab")
    req("tab.destroy", "ap")
    # Wire modifiers (input-op order: shift 1, control 2, option 4, command 8) reach the page as the matching key flags.
    m_rm = mark()
    req("tab.create", id="rm", url=ORIGIN + "/index.html?remote", w=800, h=600)
    check(wait_event(ev("loading", "rm", loading="false"), m_rm, timeout=15) is not None, "modifier page loaded")
    time.sleep(0.3)
    for n_, (wire, flag) in enumerate([(1, "shift"), (4, "alt"), (8, "meta"), (2, "ctrl")], 1):
        mk = mark()
        for ph in ("down", "up"):
            req("remoteinput", "rm", type="mouse", phase=ph, button="left", x="0.1", y="0.1", clicks=1, mods=wire)
        check(wait_event(ev("title", "rm", title="clicks %d %s" % (n_, flag)), mk, timeout=5) is not None,
              "remote mouse mods=%d -> page sees only %sKey" % (wire, flag))
    req("tab.destroy", "rm")

    r = req("geometry", "t1", w=801, h=601, scale=1)
    check(r["ok"] and r["result"]["w"] == "800" and r["result"]["h"] == "600", "geometry scale 1: even pixels %s" % r)
    r = req("geometry", "t1", w=900.4, h=700.6, scale=2)
    check(r["ok"] and r["result"]["w"] == "900" and r["result"]["h"] == "701", "geometry scale 2: integral points %s" % r)
    time.sleep(0.3)
    r, m = cdp("t1", "Runtime.evaluate", expression="[innerWidth, innerHeight]")
    print("page size after geometry:", m and m["result"]["result"])
    r, m = cdp("t1", "Runtime.evaluate", expression="devicePixelRatio")
    dpr0 = m["result"]["result"]["value"]
    r = req("zoom", "t1", level=1)
    time.sleep(0.5)
    r2, m = cdp("t1", "Runtime.evaluate", expression="devicePixelRatio")
    check(r["ok"] and m["result"]["result"]["value"] > dpr0, "zoom level 1 raises devicePixelRatio %s -> %s" % (dpr0, m["result"]["result"]["value"]))
    req("zoom", "t1", level=0)

    media_rounds(1)

    # Subresources: person-origin page loads its own server's fetch/img/WebSocket; link-local is blocked for it,
    # directly and through a redirect. After a cdp call (origin agent) the page still loads its own host, never another
    # private one (a.localhost).
    mp = mark()
    r = req("tab.create", id="tP", url=ORIGIN + "/probe.html?tag=person")
    e = wait_event(lambda e: e["event"] == "title" and e.get("tab") == "tP" and e["data"]["title"].startswith("probe person"), mp, timeout=10)
    print("person probe:", e and e["data"]["title"], [h for h in hits if "person" in h])
    check(e is not None and all(any(h.startswith("/hit/%s-person" % k) for h in hits) for k in ("fetch", "img", "ws")),
          "person-origin page: fetch/img/WebSocket to loopback load")
    check(not any("/hit-person" in h for h in hits), "no link-local request left the host")
    # Network.* stays agent-refused, and Network.* DevTools events are never forwarded as cdp{m} (IsDroppedDevToolsEvent).
    r, m = cdp("tP", "Network.enable")
    check(m and "error" in m, "agent Network.enable refused %s" % m)
    r, m = cdp("tP", "Runtime.evaluate", expression="probe('agent')", awaitPromise=True)
    print("agent probe:", m and m.get("result", {}).get("result", {}).get("value"), [h for h in hits if "agent" in h])
    check(m and all(any(h.startswith("/hit/%s-agent" % k) for h in hits) for k in ("fetch", "img")),
          "agent origin (after cdp): fetch/img to the page's own host load")
    check(any(h.startswith("/hit/cross-person") for h in hits), "person-origin page reaches another private host")
    check(m and not any(h.startswith("/hit/cross-agent") for h in hits), "agent origin: another private host blocked")
    netev = [e for e in allev[mp:] if e["event"] == "cdp" and e.get("tab") == "tP" and json.loads(e["data"]["m"]).get("method", "").startswith("Network.")]
    check(not netev, "no Network.* cdp events forwarded after agent cdp + network-producing probe (%d)" % len(netev))
    # KNOWN GAP (CEF 156, measured #341): WebSocket handshakes never reach CefResourceRequestHandler, and host-internal
    # Network.setBlockedURLs does not stop them either: {"urls":[ws/wss local patterns]}, {"urls":["*"]} (that one did
    # block the agent fetch) and {"urlPatterns":[{"urlPattern":"ws://*:*/*","block":true}]}, each with and without
    # Network.enable, all replied ok and the ws:// handshake still reached this server. Printed, not a failure; flip to
    # a check once covered (docs/internals/browser-host.md Page rules).
    print("agent WebSocket to its own host reached the server:", any(h.startswith("/hit/ws-agent") for h in hits))
    log = open(errp).read()
    check("resource load blocked (link-local" in log, "link-local subresource blocked (log)")
    check("blocked (link-local" in log and ("resource redirect blocked (link-local" in log or log.count("resource load blocked (link-local") >= 2),
          "subresource redirect to link-local blocked (log)")
    check("resource load blocked (local-network, origin agent" in log, "agent subresource to another private host blocked (log)")
    st = req("stats")
    check(st["ok"] and int(st["result"]["resources_blocked"]) > 0, "stats resources_blocked %s" % st["result"])
    req("tab.destroy", "tP")
    # tab.create origin agent with no url: the internal about:blank is not a blocked navigation.
    ma = mark()
    r = req("tab.create", id="tB", origin="agent")
    time.sleep(1)
    check(r["ok"] and wait_event(ev("nav.blocked", "tB"), ma, timeout=0) is None, "agent tab.create without url: no nav.blocked")
    req("tab.destroy", "tB")
    time.sleep(1)

    # Tab limit (16 host-side), then destroy.
    for i in range(2, 17):
        r = req("tab.create", id="t%d" % i, w=320, h=240)
        if not r["ok"]: check(False, "tab.create t%d %s" % (i, r)); break
    r = req("tab.create", id="t17", w=320, h=240)
    check(r and not r["ok"] and r["code"] == "tabLimit", "17th tab -> tabLimit %s" % r)
    time.sleep(1.5)
    wn = windows(); print("windows with 16 tabs:", wn)
    for i in range(3, 17): req("tab.destroy", "t%d" % i)
    time.sleep(1.5)
    wd = windows()
    check(wd == wn - 14, "destroying 14 tabs released 14 windows (%d -> %d)" % (wn, wd))

    # Renderer crash: reported, no host-side recovery. A media session on the tab ends tabClosed (the daemon restarts
    # it after its reload).
    mcr = Media()
    mcr.ctl("encode", tab="t1", sid="vc", bitrate=1000000, fps=30, maxPixels=640 * 360)
    check(mcr.recv(lambda r: r["sid"] == "vc", diag="first record of vc") is not None, "media session before the renderer crash streams")
    # #415: an inspector open across the page crash ends with inspector.closed{crashed}, after tab.crashed. Renderers
    # die one at a time (which one is the frontend's is unknown: measured CEF 156, it may be a reused spare older than
    # the page's, or a new one). A kill that takes the frontend first ends the inspector with the frontend's reason
    # (inspectorCrashed or disconnected, one event): it is reopened and the killing goes on, until t1's page dies.
    r = req("inspector.open", "t1")
    check(r and r["ok"] and poll(lambda: nstats().get("inspector_connected") == "1"), "inspector on t1 before the crash connects")
    m8 = mark()
    rend = pids("Percolator Browser Host Helper (Renderer)")
    print("renderer pids:", rend)
    frontend_first = []
    for x in rend:
        if wait_event(ev("tab.crashed", "t1"), m8, timeout=0) is not None: break
        mk = mark()
        os.kill(x, signal.SIGKILL)
        time.sleep(0.7)
        gone = [y for y in allev[mk:] if y["event"] == "inspector.closed"]
        if gone and wait_event(ev("tab.crashed", "t1"), mk, timeout=0) is None:
            frontend_first.append(gone[0]["data"].get("reason"))
            check(len(gone) == 1 and gone[0]["data"].get("reason") in ("inspectorCrashed", "disconnected"),
                  "frontend renderer killed -> one inspector.closed with the frontend's reason %s" % [g["data"] for g in gone])
            poll(lambda: nstats().get("inspectors_closing") == "0")
            r = req("inspector.open", "t1")
            check(r and r["ok"] and poll(lambda: nstats().get("inspector_connected") == "1"), "inspector reopened on t1")
    print("MEASURED frontend renderer died first %d time(s): %s" % (len(frontend_first), frontend_first))
    e = wait_event(ev("tab.crashed", "t1"), m8)
    check(e is not None, "renderer killed -> tab.crashed %s" % (e and e["data"]))
    ic = wait_event(ev("inspector.closed", "t1#inspector"), allev.index(e) if e else m8)
    check(ic is not None and ic["data"].get("reason") == "crashed", "page renderer crash -> inspector.closed{crashed} after tab.crashed %s" % (ic and ic["data"]))
    for x in rend:  # the rest, as before (#322 crash block: every renderer killed)
        try: os.kill(x, signal.SIGKILL)
        except ProcessLookupError: pass
    check(poll(lambda: nstats().get("inspectors") == "0" and nstats().get("inspectors_closing") == "0"), "crashed inspector released %s" % nstats())
    check(len([x for x in allev[m8:] if x["event"] == "inspector.closed"]) == len(frontend_first) + 1, "one inspector.closed per end")
    rc = mcr.recv(lambda r: r["sid"] == "vc" and r["flags"] == 0x80)
    check(rc and rc["payload"] == b"tabClosed", "renderer crash: the tab's media session ended tabClosed %s" % ((rc and rc["payload"]),))
    mcr.close()
    time.sleep(2)
    check(wait_event(ev("loading", "t1", loading="true"), m8, timeout=0) is None, "no host-side reload after the crash")
    m9 = mark()
    r = req("reload", "t1")
    check(r["ok"] and wait_event(ev("title", "t1", title="Percolator Browser Host Test"), m9) is not None, "daemon-driven reload recovers the tab")
    # The daemon clears the tab's context on tab.crashed: the host must re-emit ctx after it even if the id is unchanged.
    e = wait_event(ev("ctx", "t1"), m8)
    check(e is not None, "ctx re-emitted after the renderer crash %s" % (e and e["data"]))

    wb = windows()
    r = req("tab.destroy", "t1")
    check(r["ok"], "tab.destroy t1")
    time.sleep(1)
    check(windows() == wb - 1, "destroy released the tab window (%d -> %d)" % (wb, windows()))
    r = req("nav", "t1", url=ORIGIN + "/index.html")
    check(not r["ok"] and r["code"] == "unknownTab", "op on destroyed tab -> unknownTab")
    r = req("tab.create", id="t1", url=ORIGIN + "/index.html")
    check(r["ok"], "id reusable after destroy")
    time.sleep(1)
    # site.clear (#321): the host's own clear (cookies of the site and below, http/https storage of the site), no tab.
    # The agent cdp path still refuses Storage.* / Network.*. Origin 127.0.0.1 (a host-only cookie), default ports only.
    mk = mark()
    req("tab.create", id="sc", url=ORIGIN + "/index.html", w=300, h=200)
    check(wait_event(ev("loading", "sc", loading="false"), mk, timeout=15) is not None, "site.clear page loaded")
    time.sleep(0.3)
    r, m = cdp("sc", "Runtime.evaluate", expression="document.cookie='scj=1; path=/'; document.cookie='scp=1; path=/; Secure; SameSite=None; Partitioned'; document.cookie", returnByValue=True)
    check(m and "scj=1" in json.dumps(m), "site.clear: cookie set %s" % m)
    print("INFO site.clear partitioned cookie visible to the page: %s" % ("scp=1" in json.dumps(m)))
    for method in ("Storage.clearDataForOrigin", "Network.getAllCookies", "Storage.getCookies"):
        r, m = cdp("sc", method, **({"origin": ORIGIN} if method.startswith("Storage.clear") else {}))
        check(m and m.get("error", {}).get("code") == -32601, "site.clear: agent cdp %s still refused %s" % (method, m))
    for bad in ({"site": "Example.com"}, {"site": ""}, {"site": "a..b"}, {"site": "a.com", "x": "y"}, {}):
        r = req("site.clear", **bad)
        check(r and not r["ok"] and r["code"] == "invalidRequest", "site.clear refuses %s %s" % (bad, r))
    r = req("site.clear", site="127.0.0.1")
    check(r and r["ok"] and not r.get("result"), "site.clear 127.0.0.1 ok %s" % r)
    time.sleep(0.2)
    r, m = cdp("sc", "Runtime.evaluate", expression="document.cookie", returnByValue=True)
    check(m and "scj" not in json.dumps(m), "site.clear: cookie gone %s" % m)
    check(m and "scp" not in json.dumps(m), "site.clear: partitioned (CHIPS) cookie gone %s" % m)
    st = req("stats")["result"]
    check(st["site_clear"] == "0" and int(st["browsers"]) == int(st["tabs"]) + int(st["closing"]), "site.clear: gate open, its browser gone %s" % st)
    # Two back to back: the second may be busy or ok, never lost; the browser is gone either way.
    with send_lock:
        ids = []
        for site in ("one.test", "two.test"):
            nid[0] += 1; ids.append(nid[0])
            s.sendall((json.dumps({"id": nid[0], "op": "site.clear", "args": {"site": site}}) + "\n").encode())
    with cv:
        cv.wait_for(lambda: all(i in replies for i in ids), 15)
    rs = [replies.get(i) for i in ids]
    check(all(rs) and rs[0]["ok"] and (rs[1]["ok"] or rs[1].get("message") == "busy"), "site.clear concurrent %s" % rs)
    time.sleep(0.3)
    check(req("stats")["result"]["site_clear"] == "0", "site.clear: no job left")
    req("tab.destroy", "sc")

    # Leak check: every DevTools channel and screencast is freed with its tab.
    r, m = cdp("t1", "Runtime.evaluate", expression="1")
    req("screencast", "t1", on="true", maxw=640, maxh=400); time.sleep(0.5); req("screencast", "t1", on="false")
    st = req("stats")["result"]; print("stats with tabs:", st)
    check(st.get("activity_held") == "1", "stats activity_held 1 while a tab lives %s" % st)
    check(int(st["devtools"]) == int(st["tabs"]) and int(st["screencasts"]) == int(st["tabs"]), "one devtools + screencast per live tab %s" % st)
    for tid in ("t1", "t2"): req("tab.destroy", tid)
    time.sleep(1.5)
    st = req("stats")["result"]; print("stats after destroy:", st)
    check(st["tabs"] == "0" and st["closing"] == "0" and st["browsers"] == "0" and st["devtools"] == "0" and st["screencasts"] == "0",
          "all tabs destroyed: no browser, devtools or screencast left %s" % st)
    check(st.get("activity_held") == "0", "activity released with the last tab %s" % st)
    r = req("tab.create", id="t1", url=ORIGIN + "/index.html")
    time.sleep(1)

    # --- Native UI through the viewer (#344); the host runs with --native-timeout 3 ---
    def tj(*a):
        out = subprocess.run([TOOL, *map(str, a)], capture_output=True, text=True).stdout
        return [json.loads(l) for l in out.splitlines() if l.startswith("{")]
    def meets(w, d): return w["x"] < d["x"] + d["w"] and d["x"] < w["x"] + w["w"] and w["y"] < d["y"] + d["h"] and d["y"] < w["y"] + w["h"]
    def visible(): return [w for w in tj("bounds", p.pid) if w["onscreen"] and w["alpha"] > 0 and any(meets(w, d) for d in tj("displays"))]
    def parked(): return all(not any(meets(w, d) for d in tj("displays")) for w in tj("bounds", p.pid))
    def nclick(x, y, button="left"):
        for ph in ("down", "up"): req("input", "n1", type="mouse", phase=ph, button=button, x=x, y=y, clicks=1)
    def page(expr, gesture=False, tab="n1"):
        # The per-tab evaluate limit (20 burst, 10/s) applies to this driver too: wait out a refusal.
        for _ in range(20):
            r, m = cdp(tab, "Runtime.evaluate", expression=expr, returnByValue=True, userGesture=gesture)
            if m and "result" in m: return m["result"]["result"].get("value")
            time.sleep(0.2)
        return None
    def poll(cond, timeout=5):
        end = time.time() + timeout
        while time.time() < end:
            if cond(): return True
            time.sleep(0.15)
        return cond()
    def native(name, since, timeout=5): return wait_event(lambda e: e["event"] == name and e.get("tab") == "n1", since, timeout)
    def cancelled(nid, since, timeout=5):
        return wait_event(lambda e: e["event"] == "native.cancelled" and e["data"].get("id") == nid, since, timeout)
    def alive():
        t = time.time(); h = req("hello", timeout=2)
        return h is not None and h.get("ok") and time.time() - t < 1.0
    def nstat(key): return req("stats")["result"].get(key)  # not `stat`: the module is imported
    def ask_fonts(tab="n1", since=None):
        # Asks for local fonts; returns the permission event after `since`, or None once the page settled without one.
        # The CDP user gesture reaches the renderer at once, the browser process learns of it over another pipe:
        # under load the permission request can overtake it and the page gets SecurityError "User activation is
        # required." with no prompt (nothing asked, nothing dismissed, no embargo). Ask again until it did not.
        for attempt in range(10):
            page("__askFonts()", gesture=True, tab=tab)
            end = time.time() + 5
            while time.time() < end:
                if since is None: time.sleep(0.15)
                else:
                    e = wait_event(lambda e: e["event"] == "permission" and e.get("tab") == tab, since, 0.15)
                    if e is not None: return e
                if page("__perm()", tab=tab) != "pending": break
            if page("__perm()", tab=tab) != "denied:SecurityError": return None
            print("RETRY ask without browser-side activation (attempt %d)" % (attempt + 1))
            time.sleep(0.3)
        return None
    def dismiss_rounds(host):
        m_d = mark()
        req("tab.create", id="nd", url="http://%s:%d/native.html" % (host, PORT), w=800, h=600)
        check(wait_event(ev("loading", "nd", loading="false"), m_d, timeout=15) is not None, "dismiss tab loaded")
        req("viewer", "nd", attached="true"); req("geometry", "nd", w=800, h=600, x=100, y=100)
        def ask_nd(since):
            time.sleep(1.0)
            return ask_fonts("nd", since)
        asks = []
        for i in range(4):
            m_a = mark(); e = ask_nd(m_a); asks.append(e is not None)
            if e is None:
                print("DIAG dismiss ask %d: perm=%s" % (i + 1, page("__perm()", tab="nd")))
                break
            if i == 0:
                r = req("answer", "nd", id=e["data"]["id"], dismiss="true", allow="false")
                check(not r["ok"] and r.get("code") == "invalidRequest" and page("__perm()", tab="nd") == "pending",
                      "dismiss with a second key refused, prompt kept %s" % r)
            r = req("answer", "nd", id=e["data"]["id"], dismiss="true")
            check(r["ok"] and r["result"]["applied"] == "true" and poll(lambda: page("__perm()", tab="nd") == "denied:empty"),
                  "dismiss #%d dismisses the permission (%s)" % (i + 1, page("__perm()", tab="nd")))
        check(asks[:3] == [True, True, True], "after a dismiss the origin asks again and reaches the host %s" % asks)
        print("MEASURED fourth ask after three dismissals reached the host:", len(asks) == 4 and asks[3],
              "page:", page("__perm()", tab="nd"))
        req("tab.destroy", "nd")
    if DISMISS_LOOP:
        for n in range(DISMISS_LOOP): dismiss_rounds("d%d.localhost" % n)
        raise StressDone()
    def held(): return nstat("select_held") == "1"
    def onscreen(): return [w for w in tj("bounds", p.pid) if w["onscreen"]]
    def open_select(tab="n1"):
        # A described click on #sel; returns the menu{select} event (None if none came). Spaced by 1 s: menu events are
        # rate limited per tab (5 burst, 1/s; a dropped one is answered by policy).
        time.sleep(1.05)
        m = mark()
        for ph in ("down", "up"): req("input", tab, type="mouse", phase=ph, button="left", x=100, y=30, clicks=1)
        return wait_event(lambda e: e["event"] == "menu" and e.get("tab") == tab and e["data"].get("kind") == "select", m, 5)
    def pickers(label):
        # Date/time/colour pickers (window guard, amendment 15): never visible, cancelled, nothing chosen, no request.
        initial = {"date": "", "time": "", "color": "#000000"}
        for el in ("date", "time", "color"):
            before, shown = int(nstat("windows_suppressed") or "0"), len(onscreen())
            m = mark()
            page("document.getElementById('%s').showPicker(), 1" % el, gesture=True)
            seen, end = [], time.time() + 1.5
            while time.time() < end: seen += visible()  # sampled as fast as pbhtool runs (~20 Hz)
            check(not seen, "%s: %s picker never visible %s" % (label, el, seen))
            check(int(nstat("windows_suppressed") or "0") > before, "%s: %s picker window suppressed by the guard" % (label, el))
            check(poll(lambda: len(onscreen()) <= shown, 2), "%s: %s picker cancelled (its window gone)" % (label, el))
            check(page("document.getElementById('%s').value" % el) == initial[el], "%s: %s value unchanged" % (label, el))
            check(alive() and not any(x["event"] in ("menu", "file", "permission") for x in allev[m:]), "%s: %s picker sends no request" % (label, el))

    m_n = mark()
    r = req("tab.create", id="n1", url=ORIGIN + "/native.html", w=800, h=600)
    check(r and r["ok"], "native page tab created %s" % r)
    check(wait_event(ev("loading", "n1", loading="false"), m_n, timeout=15) is not None, "native page loaded")
    time.sleep(0.5)
    st = req("stats")["result"]
    check(st.get("select_hook") == "1", "select hook engaged on the pinned CEF %s" % st)
    # Parked (no viewer): off every display, invisible, still rendering.
    check(wait_event(ev("ctx", "n1"), m_n, timeout=10) is not None, "parked tab gets ctx")
    # No active display (display asleep or screen off: CGGetActiveDisplayList empty) = every placement check would be
    # vacuous or fail with no host bug (measured: the attached check failed only with the display asleep); skip those.
    screens = tj("displays")
    if not screens: print("SKIP window placement checks: no active display (display asleep?) %s" % tj("bounds", p.pid))
    else: check(parked(), "no viewer: every tab window is off all displays %s" % tj("bounds", p.pid))
    check(not visible(), "no viewer: no visible host window")
    check(all(w["sharing"] == 0 and w["alpha"] == 0 for w in tj("bounds", p.pid)), "tab windows: sharing none, alpha 0")
    ax = subprocess.run([TOOL, "ax", str(p.pid)], capture_output=True, text=True).stdout.strip()
    if ax == "untrusted": print("SKIP accessibility check (pbhtool not trusted for Accessibility)")
    else: check(ax == "0", "no host window in the accessibility tree (%s)" % ax)
    # The screencast sends frames on change only (a static page casts none): animate the page while casting.
    ANIM = "window.__anim = true, (function f(){ if (!window.__anim) return; document.body.style.backgroundColor = 'rgb(' + (Date.now() % 255) + ',255,255)'; requestAnimationFrame(f) })(), 1"
    STOP = "window.__anim = false, document.body.style.backgroundColor = '', 1"
    page(ANIM)
    req("screencast", "n1", on="true", maxw=640, maxh=400); time.sleep(1.5)
    sc = req("screencast", "n1", on="false")["result"]
    check(int(sc.get("frames_captured", "0")) > 10, "parked tab keeps the screencast flowing %s" % sc)
    page(STOP)
    # No viewer: policy at once, no event.
    m0 = mark()
    nclick(100, 180, "right")
    nclick(100, 30)
    time.sleep(0.5)
    nclick(60, 90)
    ask_fonts()
    page("__askGeo()", gesture=True)
    # Denied fonts resolve with no fonts (denied:empty), denied geolocation errors with code 1 (amendment 16).
    check(poll(lambda: page("__files()") == "cancel" and page("__perm()") == "denied:empty" and page("__geo()") == "denied:1"),
          "no viewer: file chooser cancelled, permissions denied (%s %s %s)" % (page("__files()"), page("__perm()"), page("__geo()")))
    check(page("__select()") == '{"value":"alpha","changes":0}' and not held(), "no viewer: select unchanged, nothing held %s" % page("__select()"))
    check(not any(e["event"] in ("menu", "file", "permission") for e in allev[m0:]), "no viewer: no native event")
    check(not visible() and alive(), "no viewer: nothing shown, main thread alive")
    check(nstat("native_pending") == "0", "no viewer: nothing left pending")
    pickers("no viewer")
    # Scroll reaches the page while the window is parked (spike: scrollY 300 parked).
    req("input", "n1", type="scroll", x=100, y=300, dx=0, dy=-300, precise="true", phase="begin")
    check(poll(lambda: (page("scrollY") or 0) > 0) and (not screens or parked()), "no viewer: scroll reaches the parked page (scrollY %s)" % page("scrollY"))
    page("scrollTo(0, 0), 1"); time.sleep(0.3)
    # Viewer attached: placed at the pane (still invisible), scroll still works.
    r = req("viewer", "n1", attached="true")
    check(r and r["ok"] and r["result"].get("attached") == "true", "viewer attach %s" % r)
    r = req("viewer", "n1", attached="yes")
    check(r and not r["ok"] and r["code"] == "invalidRequest", "viewer needs true|false")
    r = req("geometry", "n1", w=800, h=600, x=100, y=100)
    check(r["ok"], "attached: geometry %s" % r)
    if screens:
        # x/y = bottom-left on the main display (CG origin): the 800x600 window's CG top-left is (100, main h - 700).
        main = next(d for d in screens if d["x"] == 0 and d["y"] == 0)
        at = [w for w in tj("bounds", p.pid) if (w["x"], w["y"], w["w"], w["h"]) == (100, main["h"] - 700, 800, 600)]
        check(at and not parked(), "attached: geometry places the window at the pane %s" % tj("bounds", p.pid))
    check(not visible(), "attached: still invisible (alpha 0)")
    req("input", "n1", type="scroll", x=100, y=300, dx=0, dy=-300, precise="true", phase="begin")
    check(poll(lambda: (page("scrollY") or 0) > 0), "scroll reaches the page after attach (scrollY %s)" % page("scrollY"))
    page("scrollTo(0, 0), 1"); time.sleep(0.3)
    pickers("viewer")
    ws_pickers = nstat("windows_suppressed")  # nothing else in the run may trip the guard (checked before teardown)
    # Context menu. CEF Alloy's page menu (measured CEF 156) = Back, Forward, Print, View Source (no Reload): give n1 a
    # history entry so Back is enabled, then apply Back from the viewer's answer.
    m_h = mark()
    req("nav", "n1", url=ORIGIN + "/native.html?second")
    check(wait_event(lambda e: e["event"] == "loading" and e.get("tab") == "n1" and e["data"].get("loading") == "false" and e["data"].get("back") == "true", m_h, 15) is not None,
          "n1 has a history entry")
    time.sleep(0.5)
    m1 = mark()
    nclick(100, 180, "right")
    e = native("menu", m1)
    check(e is not None and e["data"]["kind"] == "context", "right click -> menu{context} %s" % (e and e["data"]))
    items = json.loads(e["data"]["items"]) if e else []
    titles = [i["title"] for i in items]
    back = next((i for i, x in enumerate(items) if x["title"] == "Back" and x["enabled"]), -1)
    check(back >= 0 and not any("Print" in t or "Source" in t or "&" in t for t in titles) and items and not items[0]["sep"] and not items[-1]["sep"],
          "context menu flattened: Back enabled, no Print/View Source, no mnemonics, no edge separators %s" % titles)
    check(alive() and not visible(), "menu pending: main thread alive, no native menu window")
    m2 = mark()
    r = req("answer", "n1", id=e["data"]["id"] if e else "1", index=back)
    check(r and r["ok"] and r["result"].get("applied") == "true", "menu answer applied %s" % r)
    check(wait_event(lambda x: x["event"] == "url" and x.get("tab") == "n1" and x["data"]["url"].endswith("/native.html"), m2, 5) is not None,
          "Back from the viewer's menu goes back")
    r = req("answer", "n1", id=e["data"]["id"] if e else "1", index=-1)
    check(r and r["ok"] and r["result"].get("applied") == "false", "a duplicate answer is ignored")
    wait_event(ev("loading", "n1", loading="false"), m2, timeout=10); time.sleep(0.5)
    time.sleep(1.05); m3 = mark(); nclick(100, 180, "right"); a1 = native("menu", m3)
    # Measured CEF 156: Chromium opens no second context menu while one is open (the broker's menu-supersedes-menu
    # rule is unit tested only): a second right click sends nothing and the open menu stays answerable.
    time.sleep(1.05); m4 = mark(); nclick(120, 190, "right"); a2 = native("menu", m4, timeout=1)
    r = req("answer", "n1", id=a1["data"]["id"] if a1 else "1", index=-1)
    check(a1 is not None and a2 is None and r["ok"] and r["result"]["applied"] == "true",
          "a second right click while a menu is open: no second menu, the open one still answers")
    r = req("answer", "n1", id="0", index="0"); check(not r["ok"] and r["code"] == "invalidRequest", "answer id 0 refused")
    r = req("answer", "n1", id="999999", index="0"); check(r["ok"] and r["result"]["applied"] == "false", "unknown id ignored")
    # Exit: an unanswered context menu times out (--native-timeout 3): native.cancelled, the CEF callback cancelled
    # (Chromium opens no second menu while one is open, so a new menu on the next right click proves the first closed).
    time.sleep(1.05); m_ct = mark(); nclick(100, 180, "right"); c1 = native("menu", m_ct)
    check(c1 is not None and cancelled(c1["data"]["id"], m_ct, timeout=8) is not None and nstat("native_pending") == "0",
          "an unanswered context menu times out: native.cancelled, nothing pending")
    time.sleep(1.05); m_c2 = mark(); nclick(100, 180, "right"); c2 = native("menu", m_c2)
    check(c2 is not None and c1 is not None and c2["data"]["id"] != c1["data"]["id"], "after the timeout a new right click opens a new menu (the old one was cancelled)")
    # Exit: viewer detach while a context menu is open: cancelled; after re-attach a new menu opens.
    m_cd = mark(); req("viewer", "n1", attached="false")
    check(c2 is not None and cancelled(c2["data"]["id"], m_cd) is not None and nstat("native_pending") == "0", "detach cancels an open context menu")
    req("viewer", "n1", attached="true"); req("geometry", "n1", w=800, h=600, x=100, y=100)
    time.sleep(1.05); m_c3 = mark(); nclick(100, 180, "right"); c3 = native("menu", m_c3)
    check(c3 is not None, "after detach + attach a new right click opens a menu (the detached one was cancelled)")
    if c3: req("answer", "n1", id=c3["data"]["id"], index=-1)
    # Links (#1228): the menu on #lnk (CSS 320,140 200x30) leads with the host's Open Link in New Tab / Copy Link; Open
    # Link = a background person popup, Copy Link = nothing opens (the viewer copied); middle click and Cmd-click =
    # background popup, Shift-Cmd-click = foreground popup; the page itself never navigates.
    def link_url(e): return e is not None and e["data"].get("url", "").endswith("/popup.html?link")
    def n1_navigated(since, timeout): return wait_event(lambda x: x["event"] == "url" and x.get("tab") == "n1", since, timeout) is not None
    time.sleep(1.05); m_l = mark(); nclick(400, 155, "right"); lm = native("menu", m_l)
    litems = json.loads(lm["data"]["items"]) if lm else []
    check(len(litems) > 2 and litems[0]["cmd"] == 26500 and litems[0]["title"] == "Open Link in New Tab" and litems[1]["cmd"] == 26501
          and litems[1].get("copy", "").endswith("/popup.html?link") and litems[2]["sep"] and "copy" not in litems[0],
          "link context menu: Open Link in New Tab, Copy Link (copy = the link), separator first %s" % [(i["title"], i.get("copy")) for i in litems[:3]])
    m_lo = mark(); r = req("answer", "n1", id=lm["data"]["id"] if lm else "1", index=0); lp = wait_event(ev("popup", "n1"), m_lo)
    check(r["ok"] and link_url(lp) and lp["data"].get("background") == "true" and lp["data"].get("origin") == "person" and lp["data"].get("gesture") == "true"
          and not n1_navigated(m_lo, 1), "Open Link in New Tab -> background person popup, page stays %s" % (lp and lp["data"]))
    time.sleep(1.05); m_l2 = mark(); nclick(400, 155, "right"); lm2 = native("menu", m_l2)
    m_lc = mark(); r = req("answer", "n1", id=lm2["data"]["id"] if lm2 else "1", index=1)
    check(lm2 is not None and r["ok"] and r["result"].get("applied") == "true" and wait_event(ev("popup", "n1"), m_lc, timeout=1) is None
          and not n1_navigated(m_lc, 0.5), "Copy Link: applied, nothing opens host-side")
    for name, button, mods, background in (("middle click", "other", 0, True), ("Cmd-click", "left", 8, True), ("Shift-Cmd-click", "left", 9, False)):
        time.sleep(0.6); m_mc = mark()
        for ph in ("down", "up"): req("input", "n1", type="mouse", phase=ph, button=button, x=400, y=155, clicks=1, mods=mods)
        lp = wait_event(ev("popup", "n1"), m_mc)
        check(link_url(lp) and (lp["data"].get("background") == "true") == background and lp["data"].get("gesture") == "true"
              and not n1_navigated(m_mc, 1), "%s on a link -> %s popup, page stays %s" % (name, "background" if background else "foreground", lp and lp["data"]))
    # <select>: held in the hook's nested run loop (amendments 13-14). A second viewed tab proves other tabs keep running.
    m_2 = mark()
    r = req("tab.create", id="n2", url=ORIGIN + "/native.html", w=800, h=600)
    check(r and r["ok"] and wait_event(ev("loading", "n2", loading="false"), m_2, timeout=15) is not None, "second native tab loaded")
    req("viewer", "n2", attached="true")
    def page2(expr, gesture=False): return page(expr, gesture, "n2")
    # The other tab casts from before the hold (the summary skips the first second; the hold lives 3 s).
    page2(ANIM)
    req("screencast", "n2", on="true", maxw=640, maxh=400)
    e = open_select()
    check(e is not None and e["data"].get("selected") == "0", "select -> menu{select} %s" % (e and e["data"]))
    stitles = [i["title"].strip() for i in json.loads(e["data"]["items"])] if e else []
    check(e is not None and "alpha" in stitles and "delta" in stitles and abs(float(e["data"]["x"]) - 20) < 3 and abs(float(e["data"]["y"]) - 20) < 6,
          "select items + rect in pane points %s %s" % (stitles, e and (e["data"]["x"], e["data"]["y"], e["data"]["w"], e["data"]["h"])))
    check(held(), "select taken: held in the nested loop (stats select_held)")
    # Liveness while held (required, amendment 13): hello, cdp on both tabs, the other tab's input and screencast.
    check(alive() and page("1+1") == 2 and page2("1+1") == 2 and not visible(), "select held: main thread, renderer and the other tab alive, nothing shown")
    c0 = int(req("screencast", "n2")["result"].get("frames_captured", "0")); time.sleep(0.8)
    sc = req("screencast", "n2", on="false")["result"]
    check(int(sc.get("frames_captured", "0")) - c0 > 10, "select held: the other tab captured %d frames in 0.8 s" % (int(sc.get("frames_captured", "0")) - c0))
    check(int(sc.get("frames_captured", "0")) > 10, "select held: the other tab's screencast keeps flowing %s" % sc)
    page2(STOP)
    # No nesting: a second select on the held tab (showPicker) or on another tab is refused at once; the held one stays.
    m_s = mark()
    log_at = os.path.getsize(errp)
    page("document.getElementById('sel').showPicker(), 1", gesture=True)
    page2("document.getElementById('sel').showPicker(), 1", gesture=True)
    time.sleep(0.5)
    check(not any(x["event"] == "menu" for x in allev[m_s:]) and held() and alive(), "a second select while one is held: refused, no event, hold kept")
    # The hook was entered and the broker refused it (Tab::Offer logs each policy answer), not merely never called.
    with open(errp) as fh: fh.seek(log_at); refused = fh.read()
    nref = {t: refused.count("tab %s: menu answered by policy" % t) for t in ("n1", "n2")}
    print("MEASURED second select while held, policy answers per tab:", nref)
    check(nref["n2"] >= 1, "the other tab's select entered the hook and was refused by the broker %s" % nref)
    check(page2("__select()") == '{"value":"alpha","changes":0}', "the refused select on the other tab chose nothing")
    # Exit: answer.
    r = req("answer", "n1", id=e["data"]["id"] if e else "1", index=stitles.index("delta") if "delta" in stitles else -1)
    check(r["ok"] and poll(lambda: page("__select()") == '{"value":"delta","changes":1}') and poll(lambda: not held()),
          "select answer chosen through its item, hold ended %s" % page("__select()"))
    # Exit: cancel (-1).
    e = open_select()
    r = req("answer", "n1", id=e["data"]["id"] if e else "1", index=-1)
    check(e is not None and r["ok"] and poll(lambda: not held()) and page("__select()") == '{"value":"delta","changes":1}', "select cancelled by -1: hold ended, value unchanged")
    # Exit: viewer detach.
    e = open_select()
    m7 = mark(); req("viewer", "n1", attached="false")
    check(e is not None and cancelled(e["data"]["id"], m7) is not None and poll(lambda: not held()) and page("__select()") == '{"value":"delta","changes":1}',
          "detach cancels an open select, hold ended, value unchanged")
    check(parked(), "detached: window parked again")
    req("viewer", "n1", attached="true"); req("geometry", "n1", w=800, h=600, x=100, y=100)
    # Exit: deadline (--native-timeout 3).
    e = open_select()
    m_t = mark()
    check(e is not None and cancelled(e["data"]["id"], m_t, timeout=8) is not None and poll(lambda: not held()) and alive(),
          "an unanswered select times out: native.cancelled, hold ended, main thread alive")
    check(page("__select()") == '{"value":"delta","changes":1}', "timed-out select chose nothing")
    # A select after the hold ended engages again (nothing stuck), here on the other tab.
    e2 = open_select("n2")
    check(e2 is not None and held(), "a later select on the other tab is taken again")
    if e2: req("answer", "n2", id=e2["data"]["id"], index=-1)
    check(poll(lambda: not held()), "other tab's select cancelled")
    # File chooser.
    m8 = mark(); nclick(60, 90); e = native("file", m8)
    # Measured CEF 156: accept ".png,image/jpeg" arrives as every extension of both types; an open chooser's default
    # path is a directory (the home folder): never sent (FileEvent sends a default in save mode only).
    exts = json.loads(e["data"]["exts"]) if e else []
    check(e is not None and e["data"]["mode"] == "open" and {"png", "jpg", "jpeg"} <= set(exts) and set(exts) <= {"png", "jpg", "jpeg", "jpe", "jfif", "pjpeg", "pjp"}
          and "default" not in e["data"], "file input -> file{open}, image extensions, no default %s" % (e and e["data"]))
    check(alive() and not visible(), "file chooser pending: main thread alive, no panel")
    fid = e["data"]["id"] if e else "1"
    r = req("answer", "n1", id=fid, paths='["relative"]'); check(not r["ok"] and r["code"] == "invalidRequest", "relative path refused")
    r = req("answer", "n1", id=fid, index="0"); check(not r["ok"] and r["code"] == "invalidRequest", "another kind's field refused")
    pick = os.path.join(base, "pick.png")
    with open(pick, "wb") as fh: fh.write(b"\x89PNG\r\n")
    r = req("answer", "n1", id=fid, paths=json.dumps([pick]))
    check(r["ok"] and r["result"]["applied"] == "true" and poll(lambda: page("__files()") == "1"), "file answer reaches the input (%s)" % page("__files()"))
    m9 = mark(); nclick(60, 90); e = native("file", m9)
    check(e is not None and cancelled(e["data"]["id"], m9, timeout=8) is not None and poll(lambda: page("__files()") == "cancel"),
          "an unanswered file chooser times out cancelled")
    # Exit: an unanswered permission prompt times out: dismissed (Tab::Refuse), the page sees denied:empty, and the
    # origin is not blocked (the fonts prompt in the Permissions block below reaches the host again).
    m_pt = mark(); p1 = ask_fonts(since=m_pt)
    check(p1 is not None and cancelled(p1["data"]["id"], m_pt, timeout=8) is not None and poll(lambda: page("__perm()") == "denied:empty"),
          "an unanswered permission times out: native.cancelled, page denied:empty (%s)" % page("__perm()"))
    # Exit: detach while a permission is open (geolocation): dismissed, page denied:1; the queued geolocation of the
    # Permissions block below still reaches the host.
    m_pd = mark(); page("__askGeo()", gesture=True); p2 = native("permission", m_pd)
    req("viewer", "n1", attached="false")
    check(p2 is not None and cancelled(p2["data"]["id"], m_pd) is not None and poll(lambda: page("__geo()") == "denied:1"),
          "detach while a permission is open: native.cancelled, page denied:1 (%s)" % page("__geo()"))
    req("viewer", "n1", attached="true"); req("geometry", "n1", w=800, h=600, x=100, y=100)
    # Permissions (each prompt below reaching the host = the dismissals above stored nothing for the origin).
    m10 = mark(); e = ask_fonts(since=m10)
    check(e is not None and json.loads(e["data"]["kinds"]) == ["local-fonts"] and e["data"]["origin"].startswith("http://127.0.0.1"), "local fonts -> permission %s" % (e and e["data"]))
    # Geolocation = the deny-only second prompt kind (getUserMedia never reaches the host: amendment 16). Measured CEF 156:
    # Chromium queues a tab's second prompt until the open one ends (the broker's one-per-tab rule is the backstop, unit
    # tested): nothing reaches the host while fonts is open, then the queued geolocation arrives as the next request.
    # Answered well inside the 3 s deadline.
    m11 = mark(); page("__askGeo()", gesture=True); time.sleep(0.3)
    check(page("__geo()") == "pending" and not any(x["event"] == "permission" for x in allev[m11:]),
          "a second permission request waits in Chromium's queue while one is open (%s)" % page("__geo()"))
    check(alive(), "permission pending: main thread alive")
    # The allow is checked as the origin's stored state (prompt -> granted), not queryLocalFonts settling: after the
    # grant Chromium enumerates the system fonts on a BEST_EFFORT ThreadPool sequence (FontEnumerationCache::Create),
    # starved under machine load (measured #459, load average ~150: 7 s to > 40 s, the browser's background workers
    # stalled and no CoreText frame in a sample while pending).
    def fonts_state():
        page("__queryPerm('local-fonts')")
        poll(lambda: page("__permState('local-fonts')") != "querying", 3)
        return page("__permState('local-fonts')")
    before = fonts_state()
    m12 = mark()
    r = req("answer", "n1", id=e["data"]["id"] if e else "1", allow="true")
    check(before == "prompt" and r["ok"] and r["result"]["applied"] == "true" and poll(lambda: fonts_state() == "granted"),
          "allowed permission reaches the page (%s -> %s)" % (before, fonts_state()))
    e = native("permission", m12)
    check(e is not None and json.loads(e["data"]["kinds"]) == ["geolocation"], "the queued geolocation -> permission{geolocation} %s" % (e and e["data"]))
    req("answer", "n1", id=e["data"]["id"] if e else "1", allow="false")
    check(poll(lambda: page("__geo()") == "denied:1"), "a viewer's deny reaches the page (%s)" % page("__geo()"))
    # Exit: renderer crash while a select is held (renderers of every tab are killed; n1 is the one checked).
    e = open_select()
    m_c = mark()
    for x in pids("Percolator Browser Host Helper (Renderer)"): os.kill(x, signal.SIGKILL)
    check(e is not None and wait_event(ev("tab.crashed", "n1"), m_c) is not None and cancelled(e["data"]["id"], m_c) is not None,
          "renderer crash while a select is held: tab.crashed + native.cancelled")
    check(poll(lambda: not held()) and alive() and nstat("native_pending") == "0", "renderer crash ended the hold, nothing pending")
    # origin person: these tabs got cdp calls (agent).
    for tab in ("n1", "n2", "t1"): req("reload", tab, origin="person")
    check(wait_event(ev("loading", "n1", loading="false"), m_c, timeout=15) is not None and
          wait_event(ev("loading", "n2", loading="false"), m_c, timeout=15) is not None, "n1, n2 recovered by a reload")
    time.sleep(0.5)
    # Tab destroyed with a request open, and with a select held (the spike's stuck loop): nothing pending, nothing held,
    # and the next select (another tab) is taken, not nested inside a stuck loop.
    m13 = mark(); nclick(60, 90); native("file", m13)
    req("tab.destroy", "n1"); time.sleep(1)
    check(nstat("native_pending") == "0" and alive(), "destroying a tab with an open request leaves nothing pending")
    m_3 = mark()
    req("tab.create", id="n3", url=ORIGIN + "/native.html", w=800, h=600)
    check(wait_event(ev("loading", "n3", loading="false"), m_3, timeout=15) is not None, "third native tab loaded")
    req("viewer", "n3", attached="true")
    e = open_select("n3")
    check(e is not None and held(), "n3 select held")
    req("tab.destroy", "n3")
    check(poll(lambda: not held(), 2) and alive() and nstat("native_pending") == "0", "destroying a tab with a select held ends the hold")
    e2 = open_select("n2")
    check(e2 is not None and held(), "after the destroyed tab's hold, another tab's select is taken (not nested)")
    if e2: req("answer", "n2", id=e2["data"]["id"], index=-1)
    check(poll(lambda: not held()) and nstat("windows_suppressed") == ws_pickers, "no foreign window outside the picker checks (%s)" % nstat("windows_suppressed"))
    # The allow above started Chromium's system font enumeration (BEST_EFFORT, see fonts_state), and CefShutdown waits
    # for it: still running at the SIGTERM below it runs into the 5 s hard exit (measured #1326, stall sample in
    # CoreText CopyMatchingFontDescriptors). n2 shares the granted origin: its query settles when the enumeration ends.
    t_f = time.time()
    ask_fonts("n2")
    check(poll(lambda: page2("__perm()") == "granted", 120),
          "system font enumeration finished before teardown (%s after %.1fs more)" % (page2("__perm()"), time.time() - t_f))
    req("tab.destroy", "n2")
    # The daemon's automatic refusal = answer{id,dismiss:"true"} (Tab::Refuse: DISMISS, never DENY), on a fresh origin
    # (localhost: Chromium's dismissal embargo counts per origin; 127.0.0.1's fonts were dismissed twice above). A dismiss
    # with a second key is invalidRequest and keeps the prompt; after a dismiss the origin asks again and reaches the host.
    # MEASURED (CEF 156): the third dismissal of an origin's kind embargoes it (Chromium's own auto-block, every dismiss
    # counts, also the daemon's): the fourth ask never reaches the host and the page sees denied.
    dismiss_rounds("localhost")
    # Leave a select held on n4 for the SIGTERM teardown below (checked there: no hard exit). Must be the block's last
    # statement: teardown signals right after it, well inside the 3 s native timeout.
    m_4 = mark()
    req("tab.create", id="n4", url=ORIGIN + "/native.html", w=800, h=600)
    check(wait_event(ev("loading", "n4", loading="false"), m_4, timeout=15) is not None, "fourth native tab loaded")
    req("viewer", "n4", attached="true")
    check(open_select("n4") is not None and held(), "n4 select held for the SIGTERM teardown")

    t1 = time.time()
    p.send_signal(signal.SIGTERM)
    p.wait(10)
    while time.time() - t1 < 10 and (pids() or os.path.exists(sock)): time.sleep(0.05)
    dt = time.time() - t1
    check(not os.path.exists(sock), "socket removed")
    check(not pids(), "no process of this run's app/socket left after %.2fs (exit %s)" % (dt, p.returncode))
    check(os.path.getsize(outp) == 0, "stdout empty")
    log = open(errp).read()
    check("leaving the message loop" in log, "SIGTERM with a held select leaves through the message loop")
    # #453: a network service starved after an inspector session is killed 1 s after the loop, never the hard exit.
    print("network service kill lines:", [l for l in log.splitlines() if "killing it (#453)" in l] or "none")
    check("shutdown timed out" not in log and dt < 5, "SIGTERM with a held select: all gone, no hard exit (%.2fs)" % dt)
    check("UNEXPECTED" not in log, "never activated (no UNEXPECTED in log)")
    print("warm-up line:", [l for l in log.splitlines() if "warm-up" in l])
    print("flush line:", [l for l in log.splitlines() if "message loop" in l])
except StressDone:
    p.send_signal(signal.SIGTERM)
    p.wait(10)
    log = open(errp).read()
    stalls = [l for l in log.splitlines() if "main thread stall" in l]
    print("main thread stall lines:", stalls or "none")
    print("network service kill lines:", [l for l in log.splitlines() if "killing it (#453)" in l] or "none")
    check("leaving the message loop" in log and "shutdown timed out" not in log,
          "SIGTERM: left through the message loop, no hard exit (#453)")
finally:
    if p.poll() is None: p.kill()
    for x in pids():
        try: os.kill(x, signal.SIGKILL)
        except Exception: pass
    srv.shutdown()
    print("stderr log:", errp)
print("FAILURES:", fails if fails else "none")
sys.exit(1 if fails else 0)
