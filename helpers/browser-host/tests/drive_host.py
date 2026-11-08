# Real-host drive for the browser host (#322): launches the built app with temp run/profile dirs (0700), serves
# tests/page on 127.0.0.1, speaks the NDJSON protocol over the socket and prints PASS/FAIL per check, then
# "FAILURES: none" or the list (exit 1). Leaves no process behind (SIGKILLs leftovers of this run only: command line
# holds this app's path or our socket path).
#   python3 -I helpers/browser-host/tests/drive_host.py "<absolute app path>" helpers/browser-host/tests/page <pbhtool>
# pbhtool: swiftc -O helpers/browser-host/tests/pbhtool.swift -o <dir>/pbhtool (counts windows by pid, prints `input`
# description args for click/key/scroll). Covers: ready, ctx/title/loading/url, one window per tab, policy (agent/person, file:, link-local,
# page-initiated, 302), subresource policy (fetch/img/WebSocket per origin, link-local, redirect), cdp (allowlist, agent Network.enable refused + no Network.* cdp events,
# agent origin), JS dialogs, popups, downloads, input descriptions (click, typing, scroll, key.unhandled; raw
# type=event, modifier key code, NaN, unknown arg -> invalidRequest + stats input_refused), geometry, zoom, screencast, event rate limits
# (dialog drop + events.dropped, title coalescing), malformed line with id, tab limit, renderer crash, leak check
# (stats devtools/screencasts back to 0), SIGTERM teardown. Auth (#341): token on fd 3 (`--token-fd 3`, never argv/env),
# `auth` first (reply consumed), probe connect+close not counted, wrong token closed silently (stats auth_failures 1),
# no --token-fd -> exit 64, second host on the same socket -> exit 75. CDP policy/bounds (#341): evaluate
# `location='file:…'` never loads (measured: no nav.blocked, Chromium stops it in the renderer), dispatchDragEvent with files and dispatchKeyEvent `commands:["paste"]` refused,
# 100 KiB evaluate with a lone surrogate refused (measured: invalidRequest from the JSON parse), audit line (no script text, no
# payload), 30 rapid evaluates -> exactly 20 run / 10 limited (measured, deterministic: pipelined faster than the refill),
# stats cdp_audited/cdp_rate_limited/input_refused, nav/tab.create url > 8 KiB -> blocked malformed, non-cdp line
# > 2 MiB -> invalidRequest with the connection kept.
import base64, functools, http.server, json, os, queue, secrets, signal, socket, stat, subprocess, sys, tempfile, threading, time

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
p = subprocess.Popen([EXE, "--socket", sock, "--profile", prof, "--token-fd", "3"], stdout=out, stderr=err,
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
def req(op, tab=None, timeout=15, **args):
    nid[0] += 1; i = nid[0]
    m = {"id": i, "op": op, "args": {k: str(v) for k, v in args.items()}}
    if tab: m["tab"] = tab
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
    refusals = [("type=event (raw bytes gone)", dict(type="event", d="AAAA", x=1, y=1)),
                ("type absent", dict(phase="down", x=1, y=1)),
                ("type=magnify", dict(type="magnify", x=1, y=1)),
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

    t1 = time.time()
    p.send_signal(signal.SIGTERM)
    p.wait(10)
    while time.time() - t1 < 10 and (pids() or os.path.exists(sock)): time.sleep(0.05)
    dt = time.time() - t1
    check(not os.path.exists(sock), "socket removed")
    check(not pids(), "no process of this run's app/socket left after %.2fs (exit %s)" % (dt, p.returncode))
    check(os.path.getsize(outp) == 0, "stdout empty")
    log = open(errp).read()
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
