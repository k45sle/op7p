#!/usr/bin/env python3
"""Stack control panel: stdlib-only HTTP server on :8099 for the phone's media stack.

Only tailnet (100.64.0.0/10) and loopback clients are served; everyone else gets 403.
Actions are POST-only, need the per-process token from the page, and a same-host Origin.
"""
import fcntl, glob, http.server, ipaddress, json, os, secrets, subprocess, threading, time
from urllib.parse import urlparse

HERE = os.path.dirname(os.path.abspath(__file__))
CTL = os.environ.get("OP7P_BIN", "/usr/local/bin/op7p")
STATE_DIR = os.environ.get("PANEL_STATE_DIR", "/var/lib/op7p/panel")
os.makedirs(STATE_DIR, exist_ok=True)
LOCK = os.path.join(STATE_DIR, "action.lock")
STATE = os.path.join(STATE_DIR, "last-action.json")
UPDATE_STATE = os.path.join(STATE_DIR, "last-update.json")
UPDATE_HISTORY = os.path.join(STATE_DIR, "update-history.log")
ALOG = os.path.join(STATE_DIR, "action.log")
STATIC_DIR = os.environ.get("PANEL_STATIC_DIR", os.path.join(HERE, "static"))
PORT = int(os.environ.get("PANEL_PORT", "8099"))
PANEL_BIND = os.environ.get("PANEL_BIND", "127.0.0.1")
TOKEN = secrets.token_urlsafe(24)
ALLOWED_USERS = {u.strip().lower() for u in os.environ.get("PANEL_ALLOWED_USERS", "").split(",") if u.strip()}
REQUIRE_TS_USER = os.environ.get("PANEL_REQUIRE_TS_USER", "") == "1"

ALLOWED = [ipaddress.ip_network("100.64.0.0/10"), ipaddress.ip_network("127.0.0.1/32")]

SERVICES = [("db", "Postgres + Redis"), ("aiostreams", "AIOStreams"), ("meta", "AIOMetadata"),
            ("cw", "CrossWatch"), ("hermes", "Hermes Auth"), ("koi", "Koi"),
            ("nginx", "nginx"), ("tunnel", "Cloudflare tunnel"),
            ("ma", "Music Assistant")]

# action name -> (label, command). Names are the only thing a client chooses.
ACTIONS = {"restart-all": ("Restart everything", [CTL, "all", "restart"]),
           "update-stack": ("Update stack", [CTL, "update"]),
           "update-cloudflared": ("Update cloudflared", [CTL, "update-cloudflared"])}
for _k, _l in SERVICES:
    ACTIONS["restart-" + _k] = ("Restart " + _l, [CTL, _k, "restart"])


def client_allowed(addr):
    """True for tailnet (CGNAT 100.64/10) or 127.0.0.1, including IPv4-mapped IPv6 forms."""
    try:
        ip = ipaddress.ip_address(addr)
    except ValueError:
        return False
    if ip.version == 6:
        if ip.ipv4_mapped is None:
            return False
        ip = ip.ipv4_mapped
    return any(ip in n for n in ALLOWED)


def origin_ok(origin, host):
    """Cross-site guard: a present Origin must name the same host:port the request was sent to."""
    if not origin:
        return True  # non-browser clients (curl); the token still applies
    return bool(host) and urlparse(origin).netloc == host


def busy():
    with open(LOCK, "a") as f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            fcntl.flock(f, fcntl.LOCK_UN)
            return False
        except OSError:
            return True


def start_action(name):
    label, cmd = ACTIONS[name]
    if busy():
        return False
    # runner.sh takes the lock itself, records state and survives restart of anything (own session).
    subprocess.Popen(["setsid", "/bin/bash", os.path.join(HERE, "runner.sh"), name, label] + cmd,
                     stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                     start_new_session=True, close_fds=True)
    for _ in range(20):  # wait briefly so the next status poll sees it running
        if busy():
            break
        time.sleep(0.05)
    return True


_cache = {"t": 0, "v": None}
_cache_lock = threading.Lock()


def status():
    with _cache_lock:
        if time.time() - _cache["t"] > 2 or _cache["v"] is None:
            try:
                out = subprocess.run([CTL, "all", "status"], capture_output=True, text=True, timeout=25).stdout
            except subprocess.TimeoutExpired:
                out = ""
            res = {}
            for line in out.splitlines():
                p = line.split(" ", 2)
                if len(p) >= 2:
                    if p[1] == "skip":
                        res[p[0]] = {"up": False, "skipped": True, "status": "skipped",
                                     "detail": p[2] if len(p) > 2 else ""}
                    else:
                        res[p[0]] = {"up": p[1] == "up", "skipped": False,
                                     "status": "up" if p[1] == "up" else "down",
                                     "detail": p[2] if len(p) > 2 else ""}
            _cache.update(t=time.time(), v=res)
        st = _cache["v"]
    services = [{"id": k, "name": l, **st.get(k, {"up": False, "skipped": False, "status": "down", "detail": "no answer"})} for k, l in SERVICES]
    try:
        with open(STATE) as f:
            last = json.load(f)
    except (OSError, ValueError):
        last = None
    try:
        with open(UPDATE_STATE) as f:
            last_update = json.load(f)
    except (OSError, ValueError):
        last_update = None
    update_history = []
    try:
        with open(UPDATE_HISTORY) as f:
            lines = [ln.strip() for ln in f if ln.strip()][-10:]
        for ln in reversed(lines):
            parts = ln.split("\t")
            if len(parts) >= 4:
                update_history.append({"ended": parts[0], "label": parts[1], "status": parts[2], "code": parts[3]})
    except OSError:
        pass
    return {"services": services, "busy": busy(), "last": last, "last_update": last_update, "update_history": update_history}


# ---- System resources: one sampler thread every 2 s, so CPU deltas stay valid for any number of viewers.
PAGE = os.sysconf("SC_PAGE_SIZE")
# service id -> substrings of a process cmdline (checked in order; first match wins)
PROC_PATTERNS = [("db", ("postgres", "redis-server")), ("aiostreams", ("packages/server/dist/server",)),
                 ("meta", ("dist/server/server.js",)), ("cw", ("crosswatch",)), ("nginx", ("nginx:",)),
                 ("tunnel", ("cloudflared",)), ("ma", ("music-assistant",)),
                 ("panel", ("panel/server.py",))]
_sys = {"v": None, "seen": 0.0}  # "seen": last time a page asked for /api/sys
IDLE_AFTER = 15  # seconds without a viewer before the sampler pauses


def _read(path, default=""):
    try:
        with open(path) as f:
            return f.read()
    except OSError:
        return default


def _cpu_times():
    out = []
    for line in _read("/proc/stat").splitlines():
        if line.startswith("cpu"):
            p = line.split()
            vals = [int(x) for x in p[1:9]]
            out.append((p[0], sum(vals), vals[3] + vals[4]))  # name, total, idle+iowait
    return out


def _meminfo():
    m = {}
    for line in _read("/proc/meminfo").splitlines():
        k, _, v = line.partition(":")
        try:
            m[k] = int(v.split()[0]) * 1024
        except (ValueError, IndexError):
            pass
    return m


def _temps():
    cpu = []
    for z in glob.glob("/sys/class/thermal/thermal_zone*"):
        t = _read(z + "/type").strip()
        if (t.startswith("cpu-") and t.endswith("-usr")) or (t.startswith("cpu") and t.endswith("-thermal")):
            try:
                cpu.append(int(_read(z + "/temp", "0")) / 1000)
            except ValueError:
                pass
    return max(cpu) if cpu else None


def _battery_dir():
    # Mainline phones expose the fuel gauge as e.g. bq27411-0, not "battery":
    # pick the power_supply entry whose 'type' reads 'Battery', preferring "battery".
    try:
        names = sorted(os.listdir("/sys/class/power_supply"))
    except OSError:
        return None
    cands = [n for n in names if _read("/sys/class/power_supply/%s/type" % n).strip() == "Battery"]
    if "battery" in cands:
        return "/sys/class/power_supply/battery/"
    if cands:
        return "/sys/class/power_supply/%s/" % cands[0]
    if "battery" in names:
        return "/sys/class/power_supply/battery/"
    return None


def _battery():
    # Linux phone battery; absent in Docker twin / containers -> all None (HUD shows dashes).
    b = _battery_dir()
    if not b:
        return {"pct": None, "temp": None, "status": None}
    def num(f, scale=1):
        try:
            return int(_read(b + f).strip()) / scale
        except ValueError:
            return None
    return {"pct": num("capacity"), "temp": num("temp", 10), "status": _read(b + "status").strip() or None}


def _net():
    rx = tx = 0
    for line in _read("/proc/net/dev").splitlines()[2:]:
        name, _, rest = line.partition(":")
        if name.strip() in ("wlan0",) or name.strip().startswith("rmnet_data"):
            p = rest.split()
            rx += int(p[0]); tx += int(p[8])
    return rx, tx


_cmd_cache = {}  # (pid, starttime) -> service id or None; only for processes older than 10 s
HZ = os.sysconf("SC_CLK_TCK")


def _procs():
    """(pid, starttime) -> (service id, cpu ticks, rss bytes) for every stack process."""
    res = {}
    seen = set()
    up = float(_read("/proc/uptime", "0").split()[0])
    for d in os.listdir("/proc"):
        if not d.isdigit():
            continue
        st = _read("/proc/%s/stat" % d)
        if not st:
            continue
        f = st.rsplit(")", 1)[-1].split()
        try:
            key = (d, f[19])  # starttime: a reused pid gets a new key
            ticks = int(f[11]) + int(f[12])  # utime + stime
        except (IndexError, ValueError):
            continue
        seen.add(key)
        k = _cmd_cache.get(key, "?")
        if k == "?":
            cmd = _read("/proc/%s/cmdline" % d).replace("\0", " ")
            k = next((s for s, pats in PROC_PATTERNS if any(p in cmd for p in pats)), None) if cmd else None
            # A just-forked child still shows its parent's cmdline until exec: classify young ones again next time.
            if up - int(f[19]) / HZ > 10:
                _cmd_cache[key] = k
        if not k:
            continue
        try:
            rss = int(_read("/proc/%s/statm" % d, "0 0").split()[1]) * PAGE
        except (IndexError, ValueError):
            rss = 0
        res[key] = (k, ticks, rss)
    for key in list(_cmd_cache):
        if key not in seen:
            del _cmd_cache[key]
    return res


def _freqs():
    out = {}
    for c in glob.glob("/sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_cur_freq"):
        try:
            out["cpu" + c.split("/cpu/cpu")[1].split("/")[0]] = int(_read(c).strip()) // 1000
        except (IndexError, ValueError):
            pass
    return out


def _sampler():
    prev = None
    while True:
        if time.time() - _sys["seen"] > IDLE_AFTER:  # nobody watching: do no work
            prev = None
            _sys["v"] = None
            time.sleep(1)
            continue
        try:
            now = time.time()
            cpu, procs, net = _cpu_times(), _procs(), _net()
            if prev:
                dt = now - prev["t"]
                pc = {n: (t, i) for n, t, i in prev["cpu"]}
                def pct(n, t, i):
                    t0, i0 = pc.get(n, (t, i))
                    return round(100 * (1 - (i - i0) / (t - t0)), 1) if t > t0 else 0.0
                total = next((t - pc["cpu"][0] for n, t, _ in cpu if n == "cpu"), 0) or 1
                m = _meminfo()
                du = os.statvfs("/")
                la = _read("/proc/loadavg").split()
                freqs = _freqs()
                svc = {k: {"cpu": 0.0, "rss": 0} for k, _ in PROC_PATTERNS}
                pp = prev["procs"]
                for key, (k, ticks, rss) in procs.items():
                    # Per-process deltas: an exiting process can't pull a service negative; a new one counts from 0.
                    old = pp.get(key)
                    svc[k]["cpu"] += max(0, ticks - (old[1] if old else 0))
                    svc[k]["rss"] += rss
                for v in svc.values():
                    v["cpu"] = round(100 * v["cpu"] / total, 1)
                _sys["v"] = {
                    "t": now,
                    "cpu": next((pct(n, t, i) for n, t, i in cpu if n == "cpu"), 0),
                    "cores": [{"id": int(n[3:]), "pct": pct(n, t, i), "mhz": freqs.get(n)} for n, t, i in cpu if n != "cpu"],
                    "load": [float(x) for x in la[:3]] if len(la) >= 3 else [],
                    "mem": {"total": m.get("MemTotal", 0), "avail": m.get("MemAvailable", 0)},
                    "swap": {"total": m.get("SwapTotal", 0), "free": m.get("SwapFree", 0)},
                    "disk": {"total": du.f_blocks * du.f_frsize, "free": du.f_bavail * du.f_frsize},
                    "temp": _temps(),
                    "bat": _battery(),
                    "net": {"rx": max(0, (net[0] - prev["net"][0]) / dt), "tx": max(0, (net[1] - prev["net"][1]) / dt)},
                    "uptime": float(_read("/proc/uptime", "0").split()[0]),
                    "svc": svc,
                }
            prev = {"t": now, "cpu": cpu, "procs": procs, "net": net}
        except Exception as e:  # keep sampling; the page shows the last good sample
            _sys["err"] = str(e)
        time.sleep(2)


def log_tail(n=16000):
    try:
        with open(ALOG, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - n))
            return f.read().decode("utf-8", "replace")
    except OSError:
        return ""


STATIC = {"/manifest.json": "application/manifest+json", "/icon-192.png": "image/png",
          "/icon-512.png": "image/png", "/chakra-regular.ttf": "font/ttf", "/chakra-medium.ttf": "font/ttf",
          "/chakra-semibold.ttf": "font/ttf", "/sw.js": "application/javascript"}


class H(http.server.BaseHTTPRequestHandler):
    server_version = "StackPanel"
    sys_version = ""

    def log_message(self, fmt, *a):
        if not self.path.startswith(("/api/status", "/api/log", "/api/sys")):
            super().log_message(fmt, *a)

    def guard(self):
        if not client_allowed(self.client_address[0]):
            self.send(403, "text/plain", b"forbidden\n")
            return False
        if ALLOWED_USERS:
            login = (self.headers.get("Tailscale-User-Login") or "").strip().lower()
            if login in ALLOWED_USERS:
                return True
            # Allow loopback CLI calls (curl) with no TS headers, unless strictly required.
            if not REQUIRE_TS_USER and not self.headers.get("X-Forwarded-For") \
                    and not self.headers.get("Tailscale-User-Login"):
                try:
                    ip = ipaddress.ip_address(self.client_address[0])
                    if ip.version == 6 and ip.ipv4_mapped is not None:
                        ip = ip.ipv4_mapped
                    if ip.is_loopback:
                        return True
                except ValueError:
                    pass
            self.send(403, "text/plain", b"forbidden\n")
            return False
        return True

    def send(self, code, ctype, body, extra=None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Referrer-Policy", "no-referrer")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def js(self, code, obj):
        self.send(code, "application/json", json.dumps(obj).encode())

    def do_GET(self):
        if not self.guard():
            return
        path = urlparse(self.path).path
        if path == "/":
            with open(os.path.join(STATIC_DIR, "index.html"), "rb") as f:
                page = f.read().replace(b"__TOKEN__", TOKEN.encode())
            self.send(200, "text/html; charset=utf-8", page)
        elif path == "/api/ping":
            self.js(200, {"ok": True})
        elif path == "/api/status":
            self.js(200, status())
        elif path == "/api/sys":
            _sys["seen"] = time.time()
            self.js(200, _sys.get("v") or {"warming": True})
        elif path == "/api/log":
            self.send(200, "text/plain; charset=utf-8", log_tail().encode())
        elif path in STATIC:
            with open(os.path.join(STATIC_DIR, path[1:]), "rb") as f:
                self.send(200, STATIC[path], f.read(), {"Cache-Control": "no-cache" if path == "/sw.js" else "max-age=86400"})
        else:
            self.send(404, "text/plain", b"not found\n")

    def do_POST(self):
        if not self.guard():
            return
        path = urlparse(self.path).path
        if not origin_ok(self.headers.get("Origin"), self.headers.get("Host")):
            return self.js(403, {"error": "bad origin"})
        if not secrets.compare_digest(self.headers.get("X-Token", "").encode("utf-8"), TOKEN.encode("utf-8")):
            return self.js(403, {"error": "bad token, reload the page"})
        if not path.startswith("/api/action/"):
            return self.js(404, {"error": "not found"})
        name = path[len("/api/action/"):]
        if name not in ACTIONS:
            return self.js(404, {"error": "unknown action"})
        if not start_action(name):
            return self.js(409, {"error": "another action is running"})
        self.js(202, {"started": name})


class Server(http.server.ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True


if __name__ == "__main__":
    threading.Thread(target=_sampler, daemon=True).start()
    Server((PANEL_BIND, PORT), H).serve_forever()
