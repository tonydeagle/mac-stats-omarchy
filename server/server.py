"""Mac Stats: a view-only stats page for this Mac, reachable only over Tailscale.

Live numbers are read only when a page asks for them. A background loop saves
one row a minute for the 24-hour graphs. Standard library only.
"""
import ctypes, ipaddress, json, os, re, shutil, socket, sqlite3, subprocess, sys, threading, time
import urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
TAILNET = ipaddress.ip_network("100.64.0.0/10")
KEEP_SECONDS = 25 * 3600
MAX_CONNECTIONS = 16      # handled at once; more are turned away
MAX_SECONDS = 15          # longest any one connection may last


def load_config():
    """Read config.json next to this file. Every setting is optional."""
    try:
        with open(os.path.join(HERE, "config.json")) as f:
            c = json.load(f)
    except FileNotFoundError:
        c = {}
    except ValueError as e:
        sys.exit(f"config.json is not valid JSON: {e}")
    try:
        port = int(c.get("port", 8787))
        disks = [(str(d["name"]), str(d["path"])) for d in c.get("disks", [])]
        services = [dict(s, name=str(s["name"])) for s in c.get("services", [])]
        hosts = [h.strip().lower() for h in c.get("hosts", [])]
    except (AttributeError, KeyError, TypeError, ValueError) as e:
        sys.exit(f"config.json has a missing or wrong value: {e!r}")
    for s in services:
        if not (str(s.get("url", "")).startswith(("http://", "https://")) or s.get("process")):
            sys.exit(f"config.json: service {s['name']!r} needs a url or a process")
    if len(services) > 20 or len(disks) > 20:
        sys.exit("config.json: at most 20 services and 20 disks")
    return port, disks or [("Internal", "/System/Volumes/Data")], services, hosts


PORT, DISKS, SERVICES, HOSTS = load_config()

libc = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
libc.mach_host_self.restype = ctypes.c_uint
HOST = libc.mach_host_self()


def run(*cmd):
    return subprocess.run(cmd, capture_output=True, text=True, timeout=3).stdout


def cpu_ticks():
    """(busy, total) ticks since boot."""
    t = (ctypes.c_uint * 4)()
    n = ctypes.c_uint(4)
    if libc.host_statistics(HOST, 3, t, ctypes.byref(n)) != 0:
        raise OSError("host_statistics failed")
    user, system, idle, nice = t
    return user + system + nice, user + system + nice + idle


def net_bytes():
    """(received, sent) over all Ethernet and Wi-Fi ports."""
    rx = tx = 0
    for line in run("/usr/sbin/netstat", "-ibn").splitlines():
        f = line.split()
        if len(f) >= 10 and re.fullmatch(r"en\d+", f[0]) and f[2].startswith("<Link"):
            rx += int(f[-5])
            tx += int(f[-2])
    return rx, tx


def memory():
    out = run("/usr/bin/vm_stat")
    page = int(re.search(r"page size of (\d+)", out).group(1))
    v = {k: int(n) for k, n in re.findall(r'^"?([^":\n]+)"?:\s+(\d+)\.', out, re.M)}
    used = (v["Anonymous pages"] - v["Pages purgeable"] + v["Pages wired down"]
            + v["Pages occupied by compressor"]) * page
    s = run("/usr/sbin/sysctl", "-n", "hw.memsize", "kern.memorystatus_vm_pressure_level",
            "vm.swapusage", "vm.loadavg", "kern.boottime").splitlines()
    return {"used": used, "total": int(s[0]),
            "pressure": {1: "normal", 2: "warning", 4: "critical"}.get(int(s[1]), "unknown"),
            "swap": float(re.search(r"used = ([\d.]+)M", s[2]).group(1)) * 1048576,
            "load": float(s[3].split()[1]),
            "boot": int(re.search(r"sec = (\d+)", s[4]).group(1))}


def tailscale_ip():
    # Only tunnel interfaces: some internet providers use the same address range.
    for block in re.split(r"\n(?=\S)", run("/sbin/ifconfig")):
        if block.startswith("utun"):
            for ip in re.findall(r"inet (\S+)", block):
                if ipaddress.ip_address(ip) in TAILNET:
                    return ip
    return None


def disks():
    out = []
    for name, path in DISKS:
        # An unplugged drive must not be reported as the internal disk.
        if path.startswith("/Volumes/") and not os.path.ismount(path):
            out.append({"name": name, "mounted": False})
            continue
        u = shutil.disk_usage(path)
        out.append({"name": name, "mounted": True, "total": u.total, "free": u.free})
    return out


def url_ok(url):
    try:
        with urllib.request.urlopen(url, timeout=2):
            return True
    except urllib.error.HTTPError as e:
        return e.code < 500                      # "please log in" still means it is running
    except (OSError, ValueError):
        return False


def services():
    procs = run("/bin/ps", "-axo", "comm=").splitlines()
    out, stop = [], time.monotonic() + 5
    for s in SERVICES:
        if s.get("url"):
            if time.monotonic() > stop:          # slow services must not hold up the page
                out.append({"name": s["name"], "state": "unknown"})
                continue
            up = url_ok(s["url"])
        else:
            want = str(s["process"])
            up = any(p == want or p.endswith("/" + want) for p in procs)
        out.append({"name": s["name"],
                    "state": "running" if up else "idle" if s.get("optional") else "down"})
    return out


NAME = run("/usr/sbin/scutil", "--get", "ComputerName").strip() or "Mac"


class Rates:
    """CPU % and network speed since the previous call."""
    def __init__(self):
        self.t, self.cpu, self.net = time.monotonic(), cpu_ticks(), net_bytes()

    def step(self):
        t, cpu, net = time.monotonic(), cpu_ticks(), net_bytes()
        secs = max(t - self.t, 0.001)
        # The tick counters are 32-bit and wrap around.
        busy = (cpu[0] - self.cpu[0]) % 2**32
        total = (cpu[1] - self.cpu[1]) % 2**32
        pct = min(100.0, 100.0 * busy / total) if total else 0.0
        rx, tx = (max(0, a - b) / secs for a, b in zip(net, self.net))
        self.t, self.cpu, self.net = t, cpu, net
        return round(pct, 1), round(rx), round(tx)


class Live:
    def __init__(self):
        self.lock, self.rates = threading.Lock(), Rates()
        self.at = self.slow_at = float("-inf")
        self.data = self.slow = None

    def get(self):
        if not self.lock.acquire(timeout=5):
            raise TimeoutError("stats are taking too long to read")
        try:
            now = time.monotonic()
            if now - self.at > 2:
                if now - self.rates.t > 10:      # nobody was watching: take a fresh short reading
                    self.rates = Rates()
                    time.sleep(0.5)
                if now - self.slow_at > 15:
                    self.slow, self.slow_at = {"disks": disks(), "services": services()}, now
                cpu, rx, tx = self.rates.step()
                self.data = {"name": NAME, "time": time.time(), "cpu": cpu, "rx": rx, "tx": tx,
                             "mem": memory(), "cores": os.cpu_count(), **self.slow}
                self.at = time.monotonic()
            return self.data
        finally:
            self.lock.release()


def database():
    db = sqlite3.connect(os.path.join(HERE, "history.db"), timeout=10)
    db.execute("CREATE TABLE IF NOT EXISTS s (t INTEGER PRIMARY KEY, cpu REAL, mem REAL, rx REAL, tx REAL)")
    return db


def history():
    db = database()
    try:
        rows = db.execute("SELECT t/300*300, avg(cpu), avg(mem), avg(rx), avg(tx) FROM s "
                          "WHERE t > ? GROUP BY 1 ORDER BY 1", (time.time() - 86400,)).fetchall()
    finally:
        db.close()
    return [[t, round(c, 1), round(m), round(r), round(x)] for t, c, m, r, x in rows]


def recorder(bound_ip):
    rates, db = Rates(), database()
    while True:
        time.sleep(60)
        try:
            cpu, rx, tx = rates.step()
            now = int(time.time())
            with db:
                db.execute("INSERT OR REPLACE INTO s VALUES (?,?,?,?,?)", (now, cpu, memory()["used"], rx, tx))
                db.execute("DELETE FROM s WHERE t < ?", (now - KEEP_SECONDS,))
            ip = tailscale_ip()
        except Exception as e:
            print("sample failed:", e, flush=True)
            continue
        if ip and ip != bound_ip:
            print("Tailscale address changed, restarting", flush=True)
            os._exit(1)                          # launchd starts it again


class Server(ThreadingHTTPServer):
    """Limits how many connections are open at once and how long each may last."""
    daemon_threads = True

    def __init__(self, ip):
        self.slots = threading.BoundedSemaphore(MAX_CONNECTIONS)
        self.open, self.open_lock = {}, threading.Lock()
        self.allowed_hosts = {f"{h}:{PORT}" for h in (ip, *HOSTS)}
        self.live = Live()
        super().__init__((ip, PORT), Handler)

    def process_request(self, request, client_address):
        if not self.slots.acquire(blocking=False):
            self.shutdown_request(request)
            return
        with self.open_lock:
            self.open[request] = time.monotonic() + MAX_SECONDS
        try:
            super().process_request(request, client_address)
        except BaseException:
            self.release(request)
            raise

    def process_request_thread(self, request, client_address):
        try:
            super().process_request_thread(request, client_address)
        finally:
            self.release(request)

    def release(self, request):
        with self.open_lock:
            if self.open.pop(request, None) is not None:
                self.slots.release()

    def service_actions(self):
        """Runs about twice a second: cut off connections that are past their time."""
        with self.open_lock:
            for request, end in self.open.items():
                if time.monotonic() > end:
                    try:
                        request.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass

    def handle_error(self, request, client_address):
        pass                                     # dropped connections are not worth logging


class Handler(BaseHTTPRequestHandler):
    server_version, sys_version = "MacStats", ""
    timeout = 5

    def allowed(self):
        if ipaddress.ip_address(self.client_address[0]) not in TAILNET:
            return False
        # Only this Mac's own address and the names in config.json, so another website cannot read this page.
        return self.headers.get("Host", "").lower() in self.server.allowed_hosts

    def do_GET(self):
        if not self.allowed():
            return self.reply(403, b"Forbidden", "text/plain")
        path = self.path.split("?", 1)[0]
        try:
            if path == "/":
                with open(os.path.join(HERE, "index.html"), "rb") as f:
                    return self.reply(200, f.read(), "text/html; charset=utf-8")
            if path in ("/api/now", "/api/history"):
                data = self.server.live.get() if path == "/api/now" else history()
                return self.reply(200, json.dumps(data).encode(), "application/json")
        except (BrokenPipeError, ConnectionResetError):
            return
        except Exception as e:
            print("request failed:", repr(e), flush=True)
            return self.reply(500, b"Could not read stats", "text/plain")
        self.reply(404, b"Not found", "text/plain")

    def reply(self, code, body, kind):
        self.send_response(code)
        for k, v in (("Content-Type", kind), ("Content-Length", str(len(body))),
                     ("Cache-Control", "no-store"), ("X-Content-Type-Options", "nosniff"),
                     ("X-Frame-Options", "DENY"), ("Content-Security-Policy",
                      "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; "
                      "connect-src 'self'; img-src data:")):
            self.send_header(k, v)
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


def main():
    if "--address" in sys.argv:                  # used by install.sh
        ip = tailscale_ip()
        print(f"http://{ip}:{PORT}" if ip else "")
        return
    while not (ip := tailscale_ip()):            # at login Tailscale may still be connecting
        time.sleep(5)
    server = Server(ip)
    threading.Thread(target=recorder, args=(ip,), daemon=True).start()
    print(f"Mac Stats on http://{ip}:{PORT}", flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
