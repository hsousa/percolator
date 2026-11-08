# Real-host drive for the browser host (#322): launches the built app with temp run/profile dirs (0700), serves
# tests/page on 127.0.0.1, speaks the NDJSON protocol over the socket and prints PASS/FAIL per check, then
# "FAILURES: none" or the list (exit 1). Leaves no process behind (SIGKILLs leftovers of this run only: command line
# holds this app's path or our socket path).
#   python3 -I helpers/browser-host/tests/drive_host.py "<absolute app path>" helpers/browser-host/tests/page <pbhtool>
# Needs Pillow (PIL) in this interpreter's site-packages: python3 -I ignores the user site (exit 2 without it).
# pbhtool: swiftc -O helpers/browser-host/tests/pbhtool.swift -o <dir>/pbhtool (counts windows by pid, prints `input`
# description args for click/key/scroll). Covers: ready, ctx/title/loading/url, one window per tab, policy (agent/person, file:, link-local,
# page-initiated, 302), subresource policy (fetch/img/WebSocket per origin, link-local, redirect), cdp (allowlist, agent Network.enable refused + no Network.* cdp events,
# agent origin), JS dialogs, popups, downloads, input descriptions (click, typing, scroll, key.unhandled; raw
# rubber band (#345: fling past the page end shifts the stripes), pinch (#345: described magnify raises visualViewport.scale, malformed refused, cancel harmless), type=event, modifier key code, NaN, unknown arg -> invalidRequest + stats input_refused), geometry, zoom, screencast, event rate limits
# (dialog drop + events.dropped, title coalescing), malformed line with id, tab limit, renderer crash, leak check
# (stats devtools/screencasts back to 0), SIGTERM teardown.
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

hits = []
class H(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        hits.append(self.path)
        if self.path.startswith("/hit/"):
            self.send_response(204); self.end_headers(); return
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
                     env={"HOME": os.environ["HOME"]}, cwd="/", pass_fds=(3,))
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

def windows():
    return int(subprocess.run([TOOL, "windows", str(p.pid)], capture_output=True, text=True).stdout.strip() or -1)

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

    r = req("tab.create", id="t1", url="about:blank")
    check(r and not r["ok"] and r["code"] == "tabExists", "duplicate id -> tabExists %s" % r)
    r = req("nav", "t1", url=ORIGIN + "/index.html?agent", origin="agent")
    check(r and not r["ok"] and r["code"] == "blocked" and r["message"] == "local-network", "agent nav to loopback blocked %s" % r)
    r = req("tab.create", id="tA", url=ORIGIN + "/index.html", origin="agent")
    check(r and not r["ok"] and r["code"] == "blocked", "agent tab.create to loopback blocked %s" % r)
    for o in ("agent", "person"):
        r = req("nav", "t1", url="file:///etc/hosts", origin=o)
        check(r and not r["ok"] and r["code"] == "blocked" and r["message"] == "scheme", "file:/// blocked for %s %s" % (o, r))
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
    rb_js("scrollTo(0, document.documentElement.scrollHeight), 1"); time.sleep(0.8)
    rb_js("scrollTo(0, document.documentElement.scrollHeight - innerHeight - 300), 1"); time.sleep(0.5)
    shots, rb_stop = [], threading.Event()
    def rb_shooter():
        while not rb_stop.is_set():
            r, m = cdp("rb", "Page.captureScreenshot", format="png")
            if m and "result" in m: shots.append(m["result"]["data"])
            time.sleep(0.03)
    rb_th = threading.Thread(target=rb_shooter); rb_th.start()
    rb_scroll(phase="begin", dy=-10)
    for i in range(5): rb_scroll(phase="change", dy=-30); time.sleep(0.016)
    rb_scroll(phase="end", dy=0)
    for i in range(40): rb_scroll(momentum="begin" if i == 0 else "change", dy=-(80 - 2 * i)); time.sleep(0.016)
    rb_scroll(momentum="end", dy=0)
    time.sleep(1.0); rb_stop.set(); rb_th.join()
    gutters = []
    for data in shots:
        im = Image.open(io.BytesIO(base64.b64decode(data))).convert("RGB")
        ys = [y for y in range(im.size[1]) if im.getpixel((20, y)) != (255, 255, 255)]
        gutters.append(im.size[1] - 1 - max(ys) if ys else im.size[1])
    print("MEASURED rubber-band gutters (device px):", gutters)
    check(len(gutters) >= 5 and max(gutters) > 0, "fling past the page end bounces: stripes shift in >= 1 frame (%d frames, max %s)" % (len(gutters), max(gutters, default=None)))
    req("tab.destroy", "rb")
    refusals = [("type=event (raw bytes gone)", dict(type="event", d="AAAA", x=1, y=1)),
                ("type absent", dict(phase="down", x=1, y=1)),
                ("type=magnify missing phase/magnification", dict(type="magnify", x=1, y=1)),
                ("type=flagsChanged", dict(type="flagsChanged", code=0x38)),
                ("modifier key code 0x36", dict(type="key", phase="down", code=0x36)),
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

    r = req("screencast", "t1", on="true", maxw=1280, maxh=800)
    check(r["ok"], "screencast on %s" % r)
    time.sleep(3)
    st = req("screencast", "t1")
    print("screencast stats:", st)
    r = req("screencast", "t1", on="false")
    print("screencast summary:", r)
    check(r["ok"] and int(r["result"].get("frames_encoded", "0")) > 0, "screencast encoded frames (%s, %s fps)" % (r["result"].get("frames_encoded"), r["result"].get("delivered_fps")))

    # Subresources: person-origin page loads its own server's fetch/img/WebSocket; link-local is blocked for it,
    # directly and through a redirect. After a cdp call (origin agent) the same loads to loopback are blocked.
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
    check(m and not any(h.startswith("/hit/fetch-agent") or h.startswith("/hit/img-agent") for h in hits),
          "agent origin (after cdp): fetch/img to loopback blocked")
    netev = [e for e in allev[mp:] if e["event"] == "cdp" and e.get("tab") == "tP" and json.loads(e["data"]["m"]).get("method", "").startswith("Network.")]
    check(not netev, "no Network.* cdp events forwarded after agent cdp + network-producing probe (%d)" % len(netev))
    # KNOWN GAP (CEF 156, measured #341): WebSocket handshakes never reach CefResourceRequestHandler, and host-internal
    # Network.setBlockedURLs does not stop them either: {"urls":[ws/wss local patterns]}, {"urls":["*"]} (that one did
    # block the agent fetch) and {"urlPatterns":[{"urlPattern":"ws://*:*/*","block":true}]}, each with and without
    # Network.enable, all replied ok and the ws:// handshake still reached this server. Printed, not a failure; flip to
    # a check once covered (helpers/browser-host/AGENTS.md).
    print("KNOWN GAP agent WebSocket to loopback reached the server:", any(h.startswith("/hit/ws-agent") for h in hits))
    log = open(errp).read()
    check("resource load blocked (link-local" in log, "link-local subresource blocked (log)")
    check("blocked (link-local" in log and ("resource redirect blocked (link-local" in log or log.count("resource load blocked (link-local") >= 2),
          "subresource redirect to link-local blocked (log)")
    check("resource load blocked (local-network, origin agent" in log, "agent loopback subresource blocked (log)")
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

    # Renderer crash: reported, no host-side recovery.
    m8 = mark()
    rend = pids("Percolator Browser Host Helper (Renderer)")
    print("renderer pids:", rend)
    for x in rend: os.kill(x, signal.SIGKILL)
    e = wait_event(ev("tab.crashed", "t1"), m8)
    check(e is not None, "renderer killed -> tab.crashed %s" % (e and e["data"]))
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
    page("__askFonts()", gesture=True)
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
    m_pt = mark(); page("__askFonts()", gesture=True); p1 = native("permission", m_pt)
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
    m10 = mark(); page("__askFonts()", gesture=True); e = native("permission", m10)
    check(e is not None and json.loads(e["data"]["kinds"]) == ["local-fonts"] and e["data"]["origin"].startswith("http://127.0.0.1"), "local fonts -> permission %s" % (e and e["data"]))
    # Geolocation = the deny-only second prompt kind (getUserMedia never reaches the host: amendment 16). Measured CEF 156:
    # Chromium queues a tab's second prompt until the open one ends (the broker's one-per-tab rule is the backstop, unit
    # tested): nothing reaches the host while fonts is open, then the queued geolocation arrives as the next request.
    # Answered well inside the 3 s deadline.
    m11 = mark(); page("__askGeo()", gesture=True); time.sleep(0.3)
    check(page("__geo()") == "pending" and not any(x["event"] == "permission" for x in allev[m11:]),
          "a second permission request waits in Chromium's queue while one is open (%s)" % page("__geo()"))
    check(alive(), "permission pending: main thread alive")
    m12 = mark()
    r = req("answer", "n1", id=e["data"]["id"] if e else "1", allow="true")
    check(r["ok"] and r["result"]["applied"] == "true" and poll(lambda: page("__perm()") == "granted"), "allowed permission reaches the page (%s)" % page("__perm()"))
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
    # origin person: these tabs got cdp calls (agent), and an agent reload of 127.0.0.1 is blocked (local-network).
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
    req("tab.destroy", "n2")
    # The daemon's automatic refusal = answer{id,dismiss:"true"} (Tab::Refuse: DISMISS, never DENY), on a fresh origin
    # (localhost: Chromium's dismissal embargo counts per origin; 127.0.0.1's fonts were dismissed twice above). A dismiss
    # with a second key is invalidRequest and keeps the prompt; after a dismiss the origin asks again and reaches the host.
    # MEASURED (CEF 156): the third dismissal of an origin's kind embargoes it (Chromium's own auto-block, every dismiss
    # counts, also the daemon's): the fourth ask never reaches the host and the page sees denied.
    m_d = mark()
    req("tab.create", id="nd", url="http://localhost:%d/native.html" % PORT, w=800, h=600)
    check(wait_event(ev("loading", "nd", loading="false"), m_d, timeout=15) is not None, "dismiss tab loaded")
    req("viewer", "nd", attached="true"); req("geometry", "nd", w=800, h=600, x=100, y=100)
    def ask_nd(since):
        time.sleep(1.0)
        page("__askFonts()", gesture=True, tab="nd")
        return wait_event(lambda e: e["event"] == "permission" and e.get("tab") == "nd", since, 5)
    asks = []
    for i in range(4):
        m_a = mark(); e = ask_nd(m_a); asks.append(e is not None)
        if e is None: break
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
    check("shutdown timed out" not in log and "leaving the message loop" in log, "SIGTERM with a held select leaves through the message loop, not the 5 s hard exit")
    check(dt < 3, "SIGTERM with a held select: all gone in %.2fs" % dt)
    check("UNEXPECTED" not in log, "never activated (no UNEXPECTED in log)")
    print("warm-up line:", [l for l in log.splitlines() if "warm-up" in l])
    print("flush line:", [l for l in log.splitlines() if "message loop" in l])
finally:
    if p.poll() is None: p.kill()
    for x in pids():
        try: os.kill(x, signal.SIGKILL)
        except Exception: pass
    srv.shutdown()
    print("stderr log:", errp)
print("FAILURES:", fails if fails else "none")
sys.exit(1 if fails else 0)
