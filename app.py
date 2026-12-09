"""
SpoofMe - set your iPhone's location from your computer. No jailbreak.

iOS has a built-in developer service for simulating GPS (Xcode uses it for app
testing). SpoofMe drives that service through the open-source pymobiledevice3
library and wraps it in a map interface.

Run from source:   python app.py
Try without a phone: python app.py --demo
"""

import bisect
import hashlib
import uuid
import ctypes
import json
import math
import os
import platform
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import webbrowser

# ---------------------------------------------------------------------------
# When packaged, there is no separate Python. SpoofMe relaunches itself with
# "--pmd3 ..." to act as the pymobiledevice3 command line tool.
# ---------------------------------------------------------------------------
if len(sys.argv) > 1 and sys.argv[1] == "--pmd3":
    # A windowed app has no console, so output goes to files the parent reads.
    for env_name, stream in (("SPOOFME_OUT", "stdout"), ("SPOOFME_ERR", "stderr")):
        target = os.environ.get(env_name)
        if target:
            setattr(sys, stream, open(target, "a", encoding="utf-8", buffering=1))
        elif getattr(sys, stream) is None:
            setattr(sys, stream, open(os.devnull, "w", encoding="utf-8"))
    from pymobiledevice3.__main__ import main as pmd3_main
    sys.argv = ["pymobiledevice3"] + sys.argv[2:]
    sys.exit(pmd3_main())

if len(sys.argv) > 1 and sys.argv[1] == "--selftest":
    # Used by the build to prove everything the app needs was packaged.
    import importlib
    out = open(os.environ.get("SPOOFME_OUT", os.devnull), "w", encoding="utf-8")
    failed = 0
    for mod in ["certifi", "flask", "webview", "pymobiledevice3.__main__", "pymobiledevice3.cli.usbmux",
                "pymobiledevice3.cli.developer", "pymobiledevice3.cli.mounter",
                "pymobiledevice3.cli.remote", "pymobiledevice3.cli.amfi"]:
        try:
            importlib.import_module(mod)
            out.write(f"ok      {mod}\n")
        except Exception as e:  # noqa: BLE001
            failed += 1
            out.write(f"FAILED  {mod}: {e!r}\n")
    static = os.path.join(getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__))), "static")
    for f in ("index.html", "vendor/maplibre-gl.js"):
        found = os.path.exists(os.path.join(static, f))
        failed += not found
        out.write(f"{'ok' if found else 'MISSING'}      static/{f}\n")
    out.close()
    sys.exit(1 if failed else 0)

from flask import Flask, jsonify, request, send_from_directory  # noqa: E402

# Python from python.org (and apps built with it) ships without trusted certificates,
# so every https request fails. Use certifi's list, which is bundled with the app.
try:
    import certifi
    SSL_CTX = ssl.create_default_context(cafile=certifi.where())
except Exception:  # noqa: BLE001
    SSL_CTX = ssl.create_default_context()


def fetch(req, timeout):
    """urlopen with working certificates."""
    return urllib.request.urlopen(req, timeout=timeout, context=SSL_CTX)

APP_NAME = "SpoofMe"
VERSION = "1.3.1"
DEMO = "--demo" in sys.argv or os.environ.get("SPOOFME_DEMO") == "1"
FROZEN = getattr(sys, "frozen", False)
HERE = getattr(sys, "_MEIPASS", os.path.dirname(os.path.abspath(__file__)))
IS_WIN, IS_MAC = sys.platform == "win32", sys.platform == "darwin"
TUNNELD = "http://127.0.0.1:49151"
NO_WINDOW = 0x08000000 if IS_WIN else 0  # CREATE_NO_WINDOW


def config_dir():
    if IS_WIN:
        base = os.environ.get("APPDATA", os.path.expanduser("~"))
    elif IS_MAC:
        base = os.path.expanduser("~/Library/Application Support")
    else:
        base = os.environ.get("XDG_CONFIG_HOME", os.path.expanduser("~/.config"))
    path = os.path.join(base, APP_NAME)
    os.makedirs(path, exist_ok=True)
    return path


def is_admin():
    try:
        return bool(ctypes.windll.shell32.IsUserAnAdmin()) if IS_WIN else os.geteuid() == 0
    except Exception:
        return False


# ---------------------------------------------------------------------------
# pymobiledevice3 helpers
# ---------------------------------------------------------------------------
def pmd3_cmd(*args):
    if FROZEN:
        return [sys.executable, "--pmd3", *args]
    return [sys.executable, "-m", "pymobiledevice3", *args]


def _tmp(suffix):
    fd, path = tempfile.mkstemp(prefix="spoofme-", suffix=suffix)
    os.close(fd)
    return path


def _read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""
    finally:
        try:
            os.remove(path)
        except OSError:
            pass


def _launch(args, out_path, err_path, wait_timeout=None):
    env = os.environ.copy()
    if FROZEN:
        env.update(SPOOFME_OUT=out_path, SPOOFME_ERR=err_path)
    out = open(out_path, "a", encoding="utf-8")
    err = out if err_path == out_path else open(err_path, "a", encoding="utf-8")
    try:
        p = subprocess.Popen(pmd3_cmd(*args), stdout=out, stderr=err, stdin=subprocess.DEVNULL,
                             env=env, creationflags=NO_WINDOW)
        if wait_timeout:
            try:
                p.wait(wait_timeout)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
                raise
        return p
    finally:
        out.close()
        if err is not out:
            err.close()


def run(*args, timeout=60):
    """Run a pymobiledevice3 command and return (exit code, stdout, stderr)."""
    out_path, err_path = _tmp(".out"), _tmp(".err")
    try:
        p = _launch(args, out_path, err_path, wait_timeout=timeout)
        return p.returncode, _read(out_path), _read(err_path)
    except subprocess.TimeoutExpired:
        _read(out_path), _read(err_path)
        return 1, "", "timed out"
    except OSError as e:
        _read(out_path), _read(err_path)
        return 1, "", str(e)


def spawn(*args):
    """Start a long-running command. Its output is kept in proc.log_path."""
    log = _tmp(".log")
    p = _launch(args, log, log)
    p.log_path = log
    return p


def major(version):
    try:
        return int(str(version).split(".")[0])
    except ValueError:
        return 0


def friendly_error(raw):
    text = (raw or "").lower()
    if "developer mode" in text or "developermode" in text:
        return "Developer Mode is off. Turn it on in Settings › Privacy & Security › Developer Mode, then restart your iPhone."
    if "pair" in text or "trust" in text or "password protected" in text:
        return "Unlock your iPhone and tap Trust on the 'Trust This Computer' prompt, then try again."
    if "tunnel" in text or "rsd" in text or "49151" in text:
        return "Couldn't open the secure connection iOS 17+ needs. Click Retry and enter your computer password if asked."
    if "image" in text and ("mount" in text or "download" in text):
        return "Couldn't prepare the developer tools on your iPhone. Check your internet connection and try again."
    if "no device" in text or "device not found" in text or "not connected" in text:
        return "Your iPhone disconnected. Plug it back in and unlock it."
    last = raw.strip().splitlines()[-1] if raw and raw.strip() else "unknown error"
    return "Something went wrong talking to your iPhone: " + last[-240:]


# ---------------------------------------------------------------------------
# Devices
# ---------------------------------------------------------------------------
def list_devices():
    if DEMO:
        return [{"udid": "DEMO-0001", "name": "iPhone 15 Pro (demo)", "ios": "18.1", "connection": "USB"}]
    code, out, _ = run("usbmux", "list", timeout=25)
    if code != 0 or "[" not in out:
        return []
    try:
        raw = json.loads(out[out.index("["):])
    except json.JSONDecodeError:
        return []
    devices, seen = [], {}
    for d in raw:
        udid = d.get("UniqueDeviceID") or d.get("Identifier") or d.get("SerialNumber") or ""
        if not udid:
            continue
        if d.get("ConnectionType") == "Network" and connection_pref() == "cable":
            continue  # the person chose cable only
        # one iPhone on both cable and Wi-Fi shows up twice: keep one entry, preferring the cable
        if udid in seen:
            if d.get("ConnectionType") == "USB" and devices[seen[udid]]["connection"] != "USB":
                devices.pop(seen[udid])
                seen = {x["udid"]: i for i, x in enumerate(devices)}
            else:
                continue
        seen[udid] = len(devices)
        devices.append({
            "udid": udid,
            "name": d.get("DeviceName", "iPhone"),
            "ios": d.get("ProductVersion", ""),
            "connection": d.get("ConnectionType", "USB"),
            "trusted": bool(d.get("ProductVersion")),
            "model": d.get("ProductType", ""),
        })
    return devices


def developer_mode_on(udid):
    if DEMO:
        return True
    code, out, err = run("amfi", "developer-mode-status", "--udid", udid, timeout=25)
    text = (out + err).strip().lower()
    if "true" in text:
        return True
    if "false" in text:
        return False
    if any(w in text for w in ("pair", "trust", "password protected", "passcode")):
        return "untrusted"
    return None  # unknown (older iOS has no such setting)


def reveal_developer_mode(udid):
    if DEMO:
        return True, ""
    code, out, err = run("amfi", "reveal-developer-mode", "--udid", udid, timeout=30)
    return code == 0, out + err


# ---------------------------------------------------------------------------
# Tunnel (iOS 17 and later need one, and it needs admin rights)
# ---------------------------------------------------------------------------
class Tunnel:
    def __init__(self):
        self.proc = None
        self.started_elevated = False

    def running(self):
        if DEMO:
            return True
        try:
            with urllib.request.urlopen(TUNNELD + "/", timeout=1.5) as r:
                return r.status == 200
        except Exception:
            return False

    def ensure(self):
        """Start the tunnel daemon if needed. Returns (ok, message)."""
        if self.running():
            return True, ""
        if is_admin():
            self.proc = spawn("remote", "tunneld")
        elif IS_MAC:
            # Ask for the password with the standard macOS dialog.
            cmd = " ".join(shell_quote(a) for a in pmd3_cmd("remote", "tunneld"))
            script = (f'do shell script "{cmd} >/dev/null 2>&1 &" with prompt '
                      f'"SpoofMe needs your password once to connect to iOS 17 or later." '
                      f'with administrator privileges')
            p = subprocess.run(["osascript", "-e", script], capture_output=True, text=True)
            if p.returncode != 0:
                return False, "SpoofMe needs your Mac password to connect to iOS 17 or later. Click Retry to try again."
            self.started_elevated = True
        elif IS_WIN:
            return False, "Close SpoofMe, then right-click it and choose Run as administrator. iOS 17 and later need it."
        else:
            return False, "Run SpoofMe with sudo to connect to iOS 17 or later."
        for _ in range(30):  # up to ~15 s for the tunnel to come up
            time.sleep(0.5)
            if self.running():
                time.sleep(1.5)  # let it discover the device
                return True, ""
        return False, "The secure connection to your iPhone didn't start. Unplug it, plug it back in and click Retry."

    def stop(self):
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
        elif self.started_elevated:
            try:
                urllib.request.urlopen(TUNNELD + "/shutdown", timeout=1)
            except Exception:
                pass


def shell_quote(s):
    return "'" + s.replace("'", "'\\''") + "'"


tunnel = Tunnel()


# ---------------------------------------------------------------------------
# Geometry and routes
# ---------------------------------------------------------------------------
def haversine(a, b):
    lat1, lon1, lat2, lon2 = map(math.radians, (a[0], a[1], b[0], b[1]))
    h = math.sin((lat2 - lat1) / 2) ** 2 + math.cos(lat1) * math.cos(lat2) * math.sin((lon2 - lon1) / 2) ** 2
    return 2 * 6371000 * math.asin(math.sqrt(h))


PROFILES = {"walk": "routed-foot", "cycle": "routed-bike", "drive": "routed-car"}


def fetch_route(waypoints, profile):
    """Road-following path through the waypoints. Falls back to straight lines."""
    if profile in PROFILES and not DEMO:
        coords = ";".join(f"{lon:.6f},{lat:.6f}" for lat, lon in waypoints)
        url = (f"https://routing.openstreetmap.de/{PROFILES[profile]}/route/v1/driving/{coords}"
               "?overview=full&geometries=geojson")
        try:
            req = urllib.request.Request(url, headers={"User-Agent": f"{APP_NAME}/{VERSION}"})
            with fetch(req, 12) as r:
                data = json.load(r)
            if data.get("code") == "Ok" and data["routes"]:
                path = [(lat, lon) for lon, lat in data["routes"][0]["geometry"]["coordinates"]]
                if len(path) >= 2:
                    return path, True
        except Exception:
            pass
    # straight line, densified so the trip looks smooth
    path = []
    for a, b in zip(waypoints, waypoints[1:]):
        n = max(2, int(haversine(a, b) / 200))
        path += [(a[0] + (b[0] - a[0]) * i / n, a[1] + (b[1] - a[1]) * i / n) for i in range(n)]
    path.append(tuple(waypoints[-1]))
    return path, False


def resample(path, speed_kmh):
    """Turn a path into timed points, one per second, moving at the given speed."""
    mps = max(0.3, speed_kmh / 3.6)
    seg = [haversine(a, b) for a, b in zip(path, path[1:])]
    total = sum(seg)
    duration = total / mps
    step = 1.0 if duration < 6 * 3600 else duration / 21600  # cap at ~21,600 points
    points, t, i, done = [], 0.0, 0, 0.0
    while True:
        target = t * mps
        while i < len(seg) and done + seg[i] < target:
            done += seg[i]
            i += 1
        if i >= len(seg):
            points.append((path[-1][0], path[-1][1], round(duration, 2)))
            break
        k = (target - done) / seg[i] if seg[i] else 0
        a, b = path[i], path[i + 1]
        points.append((a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k, round(t, 2)))
        t += step
    return points, total, duration


def write_gpx(points):
    fd, path = tempfile.mkstemp(prefix="spoofme-", suffix=".gpx")
    base = 1767225600  # 2026-01-01T00:00:00Z; only the spacing matters
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write('<?xml version="1.0" encoding="UTF-8"?>\n<gpx version="1.1" creator="SpoofMe" '
                'xmlns="http://www.topografix.com/GPX/1/1"><trk><trkseg>\n')
        for lat, lon, t in points:
            stamp = time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(base + int(t)))
            frac = f"{t % 1:.2f}"[1:]
            f.write(f'<trkpt lat="{lat:.7f}" lon="{lon:.7f}"><time>{stamp}{frac}Z</time></trkpt>\n')
        f.write("</trkseg></trk></gpx>\n")
    return path


# ---------------------------------------------------------------------------
# Location engine
# ---------------------------------------------------------------------------
class Engine:
    def __init__(self):
        self.lock = threading.RLock()
        self.device = None          # {"udid", "ios", "name"}
        self.proc = None            # running pymobiledevice3 process
        self.mode = "real"          # real | teleport | travel | paused
        self.position = None        # (lat, lon) last fixed position
        self.mounted = set()
        self.trip = None            # dict with points, start, offset, path, distance, profile, speed
        self.gpx = None
        self.watch_id = 0
        self.message = ""
        self.link = "ok"            # ok | lost (the iPhone dropped off cable/Wi-Fi while a location was set)
        self.auto_resume = False    # carry on a trip once the iPhone is back
        self.retry_at = 0

    # -- helpers --------------------------------------------------------
    @property
    def modern(self):
        return major(self.device["ios"]) >= 17 if self.device else True

    def target(self):
        return ["--tunnel", self.device["udid"]] if self.modern else ["--udid", self.device["udid"]]

    def sim(self):
        return ["developer", "dvt", "simulate-location"] if self.modern else ["developer", "simulate-location"]

    def kill(self):
        p, self.proc = self.proc, None
        if p and p.poll() is None:
            p.terminate()
            try:
                p.wait(5)
            except subprocess.TimeoutExpired:
                p.kill()
        if p is not None and getattr(p, "log_path", None):
            _read(p.log_path)  # also deletes it
        if self.gpx:
            try:
                os.remove(self.gpx)
            except OSError:
                pass
            self.gpx = None

    def prepare(self):
        if DEMO:
            return True, ""
        if not self.device:
            return False, "Connect your iPhone first."
        if self.modern:
            ok, msg = tunnel.ensure()
            if not ok:
                return False, msg
        if self.device["udid"] not in self.mounted:
            # Newer iOS versions often don't need this step, so a failure here is not fatal:
            # if the location service really needs it, start_proc reports that error instead.
            code, out, err = run("mounter", "auto-mount", *self.target(), timeout=120)
            self.mount_error = "" if code == 0 or "already mounted" in (out + err).lower() else (out + err)
            self.mounted.add(self.device["udid"])
        return True, ""

    def start_proc(self, args):
        """Start a long-running simulate-location command and confirm it took."""
        if DEMO:
            return True, ""
        proc = spawn(*self.sim(), *args)
        for _ in range(8):
            time.sleep(0.5)
            if proc.poll() is not None:
                break
        if proc.poll() not in (None, 0):
            log = _read(proc.log_path)
            self.mounted.discard(self.device["udid"])  # try the preparation step again next time
            if getattr(self, "mount_error", ""):
                log = self.mount_error + "\n" + log
            return False, friendly_error(log)
        self.proc = proc
        return True, ""

    # -- actions --------------------------------------------------------
    def select(self, device):
        with self.lock:
            if self.device and device and self.device["udid"] == device["udid"]:
                self.device = device
                return
            if device is None and self.device and self.mode != "real":
                return  # the iPhone just dropped off for a moment: keep its spot and reconnect when it's back
            self.kill()
            self.device, self.mode, self.trip, self.position = device, "real", None, None

    def teleport(self, lat, lon):
        with self.lock:
            ok, msg = self.prepare()
            if not ok:
                return False, msg
            self.kill()
            self.trip = None
            ok, msg = self.start_proc(["set", *self.target(), "--", f"{lat:.7f}", f"{lon:.7f}"])
            if ok:
                self.mode, self.position = "teleport", (lat, lon)
                self.link, self.auto_resume = "ok", False
            return ok, msg

    def travel(self, points, path, distance, profile, speed, road):
        with self.lock:
            ok, msg = self.prepare()
            if not ok:
                return False, msg
            self.kill()
            self.gpx = write_gpx(points) if not DEMO else None
            if not DEMO:
                ok, msg = self.start_proc(["play", *self.target(), "--", self.gpx, "0"])
                if not ok:
                    return False, msg
            self.trip = {"points": points, "times": [p[2] for p in points], "start": time.monotonic(),
                         "offset": 0.0, "path": path, "distance": distance, "profile": profile,
                         "speed": speed, "road": road}
            self.mode = "travel"
            self.watch_id += 1
            threading.Thread(target=self._watch_trip, args=(self.watch_id,), daemon=True).start()
            return True, ""

    def _watch_trip(self, wid):
        while True:
            time.sleep(0.5)
            with self.lock:
                if wid != self.watch_id or self.mode != "travel":
                    return
                trip = self.trip
                elapsed = time.monotonic() - trip["start"] + trip["offset"]
                proc_done = (not DEMO) and (self.proc is None or self.proc.poll() is not None)
                if proc_done and elapsed < trip["times"][-1] and self.modern:
                    # The iPhone dropped off (cable pulled, Wi-Fi blip). Hold the spot and carry on when it's back.
                    pos, t = self.current()
                    self.kill()
                    trip["offset"] = t
                    self.mode, self.position, self.auto_resume = "paused", pos, True
                    self._lost()
                    return
                if elapsed >= trip["times"][-1] or proc_done:
                    end = trip["points"][-1]
                    # Hold the destination once the trip ends.
                    self.kill()
                    ok, msg = self.start_proc(["set", *self.target(), "--", f"{end[0]:.7f}", f"{end[1]:.7f}"]) if not DEMO else (True, "")
                    self.mode, self.position = ("teleport", (end[0], end[1])) if ok else ("real", None)
                    self.message = "Arrived." if ok else msg
                    return

    def current(self):
        if self.mode == "travel" and self.trip:
            t = time.monotonic() - self.trip["start"] + self.trip["offset"]
            pts, times = self.trip["points"], self.trip["times"]
            i = bisect.bisect_right(times, t)
            if i <= 0:
                return pts[0][:2], t
            if i >= len(pts):
                return pts[-1][:2], times[-1]
            a, b = pts[i - 1], pts[i]
            k = (t - a[2]) / (b[2] - a[2]) if b[2] > a[2] else 0
            return (a[0] + (b[0] - a[0]) * k, a[1] + (b[1] - a[1]) * k), t
        if self.mode == "paused" and self.trip:
            return self.position, self.trip["offset"]
        return self.position, 0

    def pause(self):
        with self.lock:
            if self.mode != "travel":
                return False, "Nothing is moving."
            pos, t = self.current()
            self.watch_id += 1
            self.kill()
            self.trip["offset"] = t
            ok, msg = self.start_proc(["set", *self.target(), "--", f"{pos[0]:.7f}", f"{pos[1]:.7f}"])
            self.mode, self.position = "paused", pos
            return ok, msg

    def resume(self):
        with self.lock:
            if self.mode != "paused" or not self.trip:
                return False, "Nothing to resume."
            self.auto_resume = False
            t0 = self.trip["offset"]
            rest = [(lat, lon, round(t - t0, 2)) for lat, lon, t in self.trip["points"] if t > t0]
            rest.insert(0, (self.position[0], self.position[1], 0.0))
            trip = self.trip
            ok, msg = self.travel(rest, trip["path"], trip["distance"], trip["profile"], trip["speed"], trip["road"])
            if ok:  # keep the progress bar continuous
                full = trip["points"]
                self.trip.update({"points": full, "times": [p[2] for p in full], "offset": t0})
            return ok, msg

    def stop_here(self):
        with self.lock:
            if self.mode not in ("travel", "paused"):
                return True, ""
            if self.mode == "travel":
                pos, _ = self.current()
                self.watch_id += 1
                self.kill()
                ok, msg = self.start_proc(["set", *self.target(), "--", f"{pos[0]:.7f}", f"{pos[1]:.7f}"])
                self.position = pos
            else:
                ok, msg = True, ""
            self.mode, self.trip = "teleport", None
            return ok, msg

    def clear(self):
        with self.lock:
            self.watch_id += 1
            self.kill()
            if self.device and not DEMO:
                if self.modern:
                    tunnel.ensure()
                run(*self.sim(), "clear", *self.target(), timeout=30)
            self.mode, self.position, self.trip = "real", None, None
            self.link, self.auto_resume = "ok", False
            return True, ""

    # -- staying connected ---------------------------------------------
    def _lost(self):
        if self.link != "lost":
            self.link = "lost"
            self.message = ("Lost your iPhone. SpoofMe will reconnect by itself over "
                            + ("the cable" if connection_pref() == "cable" else "cable or Wi-Fi") + ".")
        self.retry_at = time.monotonic() + 2

    def keep_alive(self):
        """Runs every few seconds. On iOS 17+ the fake location only lasts while SpoofMe stays
        connected, so if the connection drops, quietly reconnect and put the location back."""
        with self.lock:
            if DEMO or not self.device or not self.modern or self.mode not in ("teleport", "paused") or not self.position:
                if self.mode == "real":
                    self.link = "ok"
                return
            alive = self.proc is not None and self.proc.poll() is None
            if alive:
                return
            self._lost() if self.link != "lost" else None
            if time.monotonic() < self.retry_at:
                return
            self.retry_at = time.monotonic() + 5
            here = [d for d in (device_cache.get("devices") or []) if d["udid"] == self.device["udid"]]
            if not here:
                return  # not back yet
            self.device = dict(here[0])
            ok, _ = self.prepare()
            if not ok:
                return
            lat, lon = self.position
            ok, _ = self.start_proc(["set", *self.target(), "--", f"{lat:.7f}", f"{lon:.7f}"])
            if not ok:
                return
            self.link = "ok"
            via = "Wi-Fi" if self.device.get("connection") == "Network" else "cable"
            if self.auto_resume and self.mode == "paused" and self.trip:
                self.auto_resume = False
                ok, _ = self.resume()
                self.message = f"Reconnected over {via}. Your trip carries on." if ok else f"Reconnected over {via}. Press Resume to carry on."
            else:
                self.message = f"Reconnected over {via}. Your iPhone is back at your spot."

    def state(self):
        with self.lock:
            pos, t = self.current()
            s = {"mode": self.mode, "position": pos, "message": self.message, "link": self.link}
            self.message = ""
            if self.trip:
                total = self.trip["times"][-1] or 1
                s["trip"] = {"progress": min(1, t / total), "remaining": max(0, total - t),
                             "distance": self.trip["distance"], "speed": self.trip["speed"],
                             "profile": self.trip["profile"], "road": self.trip["road"],
                             "path": self.trip["path"]}
            return s

    def shutdown(self):
        with self.lock:
            self.watch_id += 1
            self.kill()


engine = Engine()


class Awake:
    """Stop the computer from going to sleep while a fake location is set (the screen may still turn off)."""
    def __init__(self):
        self.proc, self.on = None, False

    def set(self, want):
        if want == self.on:
            return
        self.on = want
        try:
            if IS_MAC:
                if want:
                    self.proc = subprocess.Popen(["caffeinate", "-i", "-w", str(os.getpid())])
                elif self.proc:
                    self.proc.terminate(); self.proc = None
            elif IS_WIN:
                ES_CONTINUOUS, ES_SYSTEM_REQUIRED = 0x80000000, 0x00000001
                ctypes.windll.kernel32.SetThreadExecutionState(ES_CONTINUOUS | (ES_SYSTEM_REQUIRED if want else 0))
        except Exception:
            pass


awake = Awake()


def _keeper():
    while True:
        time.sleep(3)
        try:
            if engine.mode != "real" and not DEMO and time.time() - device_cache["at"] > 4:
                device_cache["devices"] = list_devices()
                device_cache["at"] = time.time()
            engine.keep_alive()
            awake.set(engine.mode != "real")
        except Exception:
            pass


threading.Thread(target=_keeper, daemon=True).start()


# ---------------------------------------------------------------------------
# Saved places
# ---------------------------------------------------------------------------
PLACES_FILE = os.path.join(config_dir(), "places.json")


def load_places():
    try:
        with open(PLACES_FILE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return []


def save_places(places):
    with open(PLACES_FILE, "w", encoding="utf-8") as f:
        json.dump(places[:50], f, ensure_ascii=False, indent=1)


# ---------------------------------------------------------------------------
# Web server
# ---------------------------------------------------------------------------
app = Flask(__name__, static_folder=os.path.join(HERE, "static"), static_url_path="")
device_cache = {"at": 0, "devices": [], "devmode": {}}


def coords(body, key_lat="lat", key_lon="lon"):
    lat, lon = float(body[key_lat]), float(body[key_lon])
    if not (-90 <= lat <= 90 and -180 <= lon <= 180):
        raise ValueError
    return lat, lon


def fail(msg, code=400):
    return jsonify({"ok": False, "error": msg}), code


@app.get("/")
def index():
    return send_from_directory(app.static_folder, "index.html")


@app.get("/api/devices")
def api_devices():
    now = time.time()
    if now - device_cache["at"] > 3:
        device_cache["devices"] = list_devices()
        device_cache["at"] = now
    devices = device_cache["devices"]
    any_modern = False
    for d in devices:
        cached = device_cache["devmode"].get(d["udid"])
        # "on" never changes back by itself; anything else is re-checked every few seconds
        just_trusted = cached is not None and cached[0] == "untrusted" and d["trusted"]
        if cached is None or just_trusted or (cached[0] is not True and now - cached[1] > 4):
            cached = (developer_mode_on(d["udid"]) if d["trusted"] else "untrusted", now)
            device_cache["devmode"][d["udid"]] = cached
        dm = cached[0]
        d["trusted"] = d["trusted"] and dm != "untrusted"
        d["developerMode"] = dm if dm in (True, False) else None
        d["needsTunnel"] = major(d["ios"]) >= 17
        any_modern = any_modern or d["needsTunnel"]
        # keep the selected iPhone's details current (its iOS version is unknown until it's trusted)
        if engine.device and engine.device["udid"] == d["udid"] and engine.device.get("ios") != d["ios"]:
            engine.device = dict(d)
    return jsonify({"devices": devices, "admin": is_admin() or DEMO, "platform": platform.system(),
                    "demo": DEMO, "version": VERSION,
                    "tunnel": True if DEMO else (tunnel.running() if any_modern else None)})


@app.post("/api/check")
def api_check():
    """'Check again': forget everything cached about the iPhone and look afresh."""
    device_cache["devmode"].clear()
    device_cache["at"] = 0
    return api_devices()


@app.post("/api/connect")
def api_connect():
    """Setup guide's last step: open the secure connection iOS 17+ needs (asks for the password once)."""
    if not engine.device:
        return fail("Connect your iPhone first.")
    if DEMO or major(engine.device["ios"]) < 17:
        return jsonify({"ok": True})
    ok, msg = tunnel.ensure()
    return jsonify({"ok": True}) if ok else fail(msg, 500)


SETTINGS_FILE = os.path.join(config_dir(), "settings.json")


def connection_pref():
    """'auto' = cable or Wi-Fi, whichever is there (cable first). 'cable' = cable only."""
    return load_settings().get("connection", "auto")


def load_settings():
    try:
        with open(SETTINGS_FILE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return {}


@app.get("/api/settings")
def api_settings():
    return jsonify(load_settings())


@app.post("/api/settings")
def api_settings_save():
    s = load_settings()
    s.update({k: v for k, v in (request.get_json(force=True) or {}).items() if k in ("onboarded", "readyDevices", "connection")})
    if "connection" in s and s["connection"] not in ("auto", "cable"):
        s["connection"] = "auto"
    device_cache["at"] = 0  # re-list iPhones with the new choice
    with open(SETTINGS_FILE, "w", encoding="utf-8") as f:
        json.dump(s, f)
    return jsonify({"ok": True, **s})


# ---------------------------------------------------------------------------
# Membership: 24 hours free per computer, then a subscription bought on
# spoofme.net (Paddle). The trial clock and purchases live on a small server,
# so reinstalling doesn't reset the trial. If the server can't be reached,
# SpoofMe keeps working on what it last knew (and a local trial clock).
# ---------------------------------------------------------------------------
SITE = "https://spoofme.net"
DEFAULT_API = "https://spoofme-api.toxxicadi.workers.dev"
TRIAL_SECONDS = 24 * 3600
OFFLINE_GRACE = 3 * 24 * 3600
LICENSE_FILE = os.path.join(config_dir(), "license.json")
_lic_lock = threading.Lock()


def _machine_id():
    raw = ""
    try:
        if IS_MAC:
            out = subprocess.run(["ioreg", "-rd1", "-c", "IOPlatformExpertDevice"],
                                 capture_output=True, text=True, timeout=5).stdout
            for line in out.splitlines():
                if "IOPlatformUUID" in line:
                    raw = line.split("=")[-1].strip().strip('"')
        elif IS_WIN:
            import winreg  # noqa: PLC0415
            key = winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, r"SOFTWARE\Microsoft\Cryptography", 0,
                                 winreg.KEY_READ | getattr(winreg, "KEY_WOW64_64KEY", 0))
            raw = winreg.QueryValueEx(key, "MachineGuid")[0]
        else:
            with open("/etc/machine-id", encoding="utf-8") as f:
                raw = f.read().strip()
    except Exception:  # noqa: BLE001
        raw = ""
    return raw


def _lic_load():
    try:
        with open(LICENSE_FILE, encoding="utf-8") as f:
            return json.load(f)
    except (OSError, json.JSONDecodeError):
        return {}


def _lic_save(d):
    tmp = LICENSE_FILE + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(d, f)
    os.replace(tmp, LICENSE_FILE)


def device_id():
    d = _lic_load()
    if d.get("device"):
        return d["device"]
    raw = _machine_id() or ("rnd-" + uuid.uuid4().hex)
    dev = "d" + hashlib.sha256(("spoofme:" + raw).encode()).hexdigest()[:31]
    d["device"] = dev
    d.setdefault("first_run", time.time())
    _lic_save(d)
    return dev


def api_base():
    d = _lic_load()
    if d.get("api") and time.time() - d.get("api_at", 0) < 6 * 3600:
        return d["api"]
    try:
        with fetch(urllib.request.Request(SITE + "/config.json", headers={"User-Agent": "SpoofMe/" + VERSION}), 6) as r:
            api = json.loads(r.read().decode()).get("api") or DEFAULT_API
        d = _lic_load()
        d["api"], d["api_at"] = api, time.time()
        _lic_save(d)
        return api
    except Exception:  # noqa: BLE001
        return d.get("api") or DEFAULT_API


def _api(method, path, body=None, timeout=8):
    url = api_base().rstrip("/") + path
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method,
                                 headers={"Content-Type": "application/json", "User-Agent": "SpoofMe/" + VERSION})
    try:
        with fetch(req, timeout) as r:
            return r.status, json.loads(r.read().decode() or "{}")
    except urllib.error.HTTPError as e:
        try:
            return e.code, json.loads(e.read().decode() or "{}")
        except Exception:  # noqa: BLE001
            return e.code, {}


def license_state(force=False):
    """What the app may do right now, and what to show in the UI."""
    with _lic_lock:
        dev = device_id()
        d = _lic_load()
        now = time.time()
        if DEMO:
            return {"allowed": True, "kind": "member", "plan": "demo", "device": dev}
        if force or now - d.get("checked_at", 0) > 600:
            try:
                code, j = _api("GET", "/v1/status?device=" + urllib.parse.quote(dev))
                if code == 200 and "trial_ends" in j:
                    d.update({"server": j, "checked_at": now, "server_offset": j.get("now", now) - now})
                    _lic_save(d)
            except Exception:  # noqa: BLE001
                pass
        srv = d.get("server")
        fresh = srv and now - d.get("checked_at", 0) < OFFLINE_GRACE
        offline = not srv or now - d.get("checked_at", 0) > 900
        member = (srv or {}).get("member") or None
        if member and member.get("active") and fresh:
            return {"allowed": True, "kind": "member", "plan": member.get("plan"), "ends_at": member.get("ends_at"),
                    "status": member.get("status"), "device": dev, "offline": offline}
        if srv and fresh:
            trial_ends = srv["trial_ends"]
            left = trial_ends - (now + d.get("server_offset", 0))
        else:
            trial_ends = d.get("first_run", now) + TRIAL_SECONDS
            left = trial_ends - now
        if left > 0:
            return {"allowed": True, "kind": "trial", "left": int(left), "trial_ends": trial_ends, "device": dev,
                    "offline": offline}
        return {"allowed": False, "kind": "expired", "device": dev, "offline": offline,
                "had_member": bool(member)}


def require_license():
    st = license_state()
    if st["allowed"]:
        return None
    resp = jsonify({"ok": False, "paywall": True,
                    "error": "Your free day is over. Get a SpoofMe membership to keep changing your location."})
    resp.status_code = 402
    return resp


@app.get("/api/license")
def api_license():
    return jsonify(license_state(force=request.args.get("refresh") == "1"))


@app.post("/api/license/buy")
def api_license_buy():
    plan = "year" if (request.get_json(force=True) or {}).get("plan") == "year" else "month"
    url = f"{SITE}/buy?device={urllib.parse.quote(device_id())}&plan={plan}"
    webbrowser.open(url)
    return jsonify({"ok": True, "url": url})


@app.post("/api/license/claim")
def api_license_claim():
    code = str((request.get_json(force=True) or {}).get("code", "")).strip()
    if not code:
        return fail("Paste the code from your receipt or the thank-you screen.")
    try:
        status, j = _api("POST", "/v1/claim", {"device": device_id(), "code": code}, timeout=15)
    except Exception:  # noqa: BLE001
        return fail("Couldn't reach SpoofMe's server. Check your internet connection and try again.", 503)
    if status != 200 or not j.get("ok"):
        return fail(j.get("error") or "That code didn't work. Check it and try again.", 400)
    return jsonify({"ok": True, **license_state(force=True)})


@app.post("/api/license/manage")
def api_license_manage():
    webbrowser.open(SITE + "/refunds")
    return jsonify({"ok": True})


@app.post("/api/select")
def api_select():
    body = request.get_json(force=True)
    dev = next((d for d in device_cache["devices"] if d["udid"] == body.get("udid")), None)
    engine.select(dev)
    return jsonify({"ok": dev is not None})


@app.post("/api/devmode/refresh")
def api_devmode_refresh():
    device_cache["devmode"].clear()
    device_cache["at"] = 0
    return jsonify({"ok": True})


@app.post("/api/devmode/reveal")
def api_devmode_reveal():
    if not engine.device:
        return fail("Connect your iPhone first.")
    ok, out = reveal_developer_mode(engine.device["udid"])
    return jsonify({"ok": ok}) if ok else fail(friendly_error(out), 500)


ui = {"last_seen": 0.0, "browser": False, "quit": False}


@app.get("/api/state")
def api_state():
    ui["last_seen"] = time.time()
    s = engine.state()
    s["browser"] = ui["browser"]
    return jsonify(s)


@app.post("/api/quit")
def api_quit():
    ui["quit"] = True
    return jsonify({"ok": True})


@app.post("/api/teleport")
def api_teleport():
    blocked = require_license()
    if blocked:
        return blocked
    try:
        lat, lon = coords(request.get_json(force=True))
    except (KeyError, TypeError, ValueError):
        return fail("Pick a spot on the map first.")
    if not engine.device:
        return fail("Connect your iPhone first.")
    ok, msg = engine.teleport(lat, lon)
    return jsonify({"ok": True, "state": engine.state()}) if ok else fail(msg, 500)


def build_trip(body):
    pts = [(float(p["lat"]), float(p["lon"])) for p in body.get("points", [])]
    if len(pts) < 2:
        raise ValueError("Add a start and a destination.")
    profile = body.get("profile", "walk")
    speed = float(body.get("speed", 5))
    if not 1 <= speed <= 1000:
        raise ValueError("Speed must be between 1 and 1000 km/h.")
    path, road = fetch_route(pts, "straight" if body.get("straight") else profile)
    points, distance, duration = resample(path, speed)
    return points, path, distance, duration, profile, speed, road


@app.post("/api/route")
def api_route():
    try:
        points, path, distance, duration, profile, speed, road = build_trip(request.get_json(force=True))
    except (KeyError, TypeError, ValueError) as e:
        return fail(str(e) if str(e) else "Couldn't plan that trip.")
    step = max(1, len(path) // 1500)
    return jsonify({"ok": True, "path": path[::step] + [path[-1]], "distance": distance,
                    "duration": duration, "road": road})


@app.post("/api/travel")
def api_travel():
    blocked = require_license()
    if blocked:
        return blocked
    if not engine.device:
        return fail("Connect your iPhone first.")
    try:
        points, path, distance, duration, profile, speed, road = build_trip(request.get_json(force=True))
    except (KeyError, TypeError, ValueError) as e:
        return fail(str(e) if str(e) else "Couldn't plan that trip.")
    step = max(1, len(path) // 1500)
    ok, msg = engine.travel(points, path[::step] + [path[-1]], distance, profile, speed, road)
    return jsonify({"ok": True, "state": engine.state()}) if ok else fail(msg, 500)


@app.post("/api/pause")
def api_pause():
    ok, msg = engine.pause()
    return jsonify({"ok": True, "state": engine.state()}) if ok else fail(msg, 409)


@app.post("/api/resume")
def api_resume():
    ok, msg = engine.resume()
    return jsonify({"ok": True, "state": engine.state()}) if ok else fail(msg, 409)


@app.post("/api/stop")
def api_stop():
    ok, msg = engine.stop_here()
    return jsonify({"ok": True, "state": engine.state()}) if ok else fail(msg, 500)


@app.post("/api/clear")
def api_clear():
    engine.clear()
    return jsonify({"ok": True, "state": engine.state()})


@app.get("/api/places")
def api_places():
    return jsonify({"places": load_places()})


@app.post("/api/places")
def api_places_add():
    body = request.get_json(force=True)
    try:
        lat, lon = coords(body)
    except (KeyError, TypeError, ValueError):
        return fail("Invalid place.")
    name = str(body.get("name") or f"{lat:.4f}, {lon:.4f}")[:60]
    places = [p for p in load_places() if not (abs(p["lat"] - lat) < 1e-5 and abs(p["lon"] - lon) < 1e-5)]
    places.insert(0, {"name": name, "lat": lat, "lon": lon})
    save_places(places)
    return jsonify({"ok": True, "places": places})


@app.delete("/api/places/<int:index>")
def api_places_delete(index):
    places = load_places()
    if 0 <= index < len(places):
        places.pop(index)
        save_places(places)
    return jsonify({"ok": True, "places": places})


# ---------------------------------------------------------------------------
# Map tiles: fetched through the app so it can switch sources if one stops working.
# None of these need an API key.
# ---------------------------------------------------------------------------
TILE_SOURCES = [
    {"id": "esri-dark", "dark": True, "max": 16,
     "url": "https://server.arcgisonline.com/ArcGIS/rest/services/Canvas/World_Dark_Gray_Base/MapServer/tile/{z}/{y}/{x}",
     "attr": "Tiles © Esri, HERE, Garmin, © OpenStreetMap contributors"},
    {"id": "osm", "dark": False, "max": 19,
     "url": "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
     "attr": "© OpenStreetMap contributors"},
]
tiles = {"source": None, "cache": {}, "lock": threading.Lock()}


def _get_tile(src, z, x, y):
    req = urllib.request.Request(src["url"].format(z=z, x=x, y=y),
                                 headers={"User-Agent": f"{APP_NAME}/{VERSION} (desktop app)"})
    with fetch(req, 10) as r:
        kind = r.headers.get("Content-Type", "")
        if r.status != 200 or not kind.startswith("image/"):
            raise ValueError("not an image")
        return r.read(), kind


def tile_source():
    """Pick the first source that answers with a real image, once per run."""
    with tiles["lock"]:
        if tiles["source"] is None:
            for src in TILE_SOURCES:
                try:
                    _get_tile(src, 2, 2, 1)
                    tiles["source"] = src  # remember only a source that worked
                    break
                except Exception:
                    continue
        return tiles["source"] or TILE_SOURCES[-1]


@app.get("/api/map")
def api_map():
    src = tile_source()
    return jsonify({"attribution": src["attr"], "dark": src["dark"], "maxNativeZoom": src["max"]})


@app.get("/tiles/<int:z>/<int:x>/<int:y>.png")
def map_tile(z, x, y):
    src = tile_source()
    if not (0 <= z <= src["max"]) or not (0 <= x < 2 ** z) or not (0 <= y < 2 ** z):
        return "", 404
    key = (src["id"], z, x, y)
    hit = tiles["cache"].get(key)
    if hit is None:
        try:
            hit = _get_tile(src, z, x, y)
        except Exception:
            return "", 502
        if len(tiles["cache"]) > 3000:
            tiles["cache"].clear()
        tiles["cache"][key] = hit
    data, kind = hit
    resp = app.response_class(data, mimetype=kind)
    resp.headers["Cache-Control"] = "max-age=604800"
    return resp


place_names = {}


@app.get("/api/reverse")
def api_reverse():
    """Short place name for coordinates, e.g. 'Manhattan, New York'."""
    try:
        lat, lon = coords(request.args)
    except (KeyError, TypeError, ValueError):
        return fail("Invalid place.")
    key = (round(lat, 3), round(lon, 3))
    if key not in place_names:
        url = "https://nominatim.openstreetmap.org/reverse?" + urllib.parse.urlencode(
            {"format": "json", "lat": lat, "lon": lon, "zoom": 14, "accept-language": "en"})
        try:
            req = urllib.request.Request(url, headers={"User-Agent": f"{APP_NAME}/{VERSION}"})
            with fetch(req, 10) as r:
                a = json.load(r).get("address", {})
        except Exception:  # noqa: BLE001
            return jsonify({"name": None})
        local = a.get("suburb") or a.get("neighbourhood") or a.get("city_district") or a.get("town") or a.get("village")
        city = a.get("city") or a.get("town") or a.get("state_district") or a.get("county") or a.get("state")
        parts = [x for x in (local, city) if x] or [a.get("country")]
        if local and city and local == city:
            parts = [city, a.get("country")]
        place_names[key] = ", ".join(dict.fromkeys(x for x in parts if x)) or None
    return jsonify({"name": place_names[key]})


whereami_cache = {}


@app.get("/api/whereami")
def api_whereami():
    """Approximate real location of this computer from its internet address."""
    if "result" not in whereami_cache:
        result = None
        for url in ("https://ipwho.is/", "https://ipapi.co/json/"):
            try:
                req = urllib.request.Request(url, headers={"User-Agent": f"{APP_NAME}/{VERSION}"})
                with fetch(req, 8) as r:
                    d = json.load(r)
                lat, lon = float(d["latitude"]), float(d["longitude"])
                result = {"lat": lat, "lon": lon,
                          "name": ", ".join(x for x in (d.get("city"), d.get("country") or d.get("country_name")) if x)}
                break
            except Exception:  # noqa: BLE001
                continue
        if result is None:
            return jsonify({"ok": False}), 502
        whereami_cache["result"] = result
    return jsonify({"ok": True, **whereami_cache["result"]})


@app.get("/api/search")
def api_search():
    q = request.args.get("q", "").strip()
    if not q:
        return jsonify({"results": []})
    url = "https://nominatim.openstreetmap.org/search?" + urllib.parse.urlencode({"format": "json", "limit": 6, "q": q})
    try:
        req = urllib.request.Request(url, headers={"User-Agent": f"{APP_NAME}/{VERSION}"})
        with fetch(req, 10) as r:
            data = json.load(r)
        return jsonify({"results": [{"name": d["display_name"], "lat": float(d["lat"]), "lon": float(d["lon"])} for d in data]})
    except Exception as e:  # noqa: BLE001
        return fail(f"Search isn't available right now ({type(e).__name__}: {str(e)[:120]}).", 502)


# ---------------------------------------------------------------------------
# Startup
# ---------------------------------------------------------------------------
def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def shutdown():
    engine.shutdown()
    tunnel.stop()


def main():
    import atexit
    atexit.register(shutdown)
    port = free_port()
    url = f"http://127.0.0.1:{port}/"
    server = threading.Thread(target=lambda: app.run(host="127.0.0.1", port=port, threaded=True, use_reloader=False),
                              daemon=True)
    server.start()
    for _ in range(50):  # wait for the server
        try:
            urllib.request.urlopen(url + "api/state", timeout=0.3)
            break
        except Exception:
            time.sleep(0.1)

    if "--browser" not in sys.argv:
        try:
            import webview
            webview.create_window(APP_NAME, url, width=1240, height=800, min_size=(900, 600),
                                  background_color="#09090B")
            webview.start()
            return
        except Exception:
            pass  # no native window available: use the browser
    # Browser fallback: quit when the tab has been closed for a minute, or on Quit.
    ui["browser"] = True
    webbrowser.open(url)
    print(f"{APP_NAME} is running at {url}  (press Ctrl+C to quit)")
    started = time.time()
    try:
        while server.is_alive() and not ui["quit"]:
            time.sleep(1)
            seen = ui["last_seen"] or started
            if time.time() - seen > 60 and engine.mode in ("real",):
                break
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
