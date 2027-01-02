#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# Adaptive Chromium Ozone-Wayland launcher for Tech-Web on Sailfish OS, supporting both
# full browser and isolated WebApp/PWA modes with per-profile Wayland sockets and GPU fallback.
#
# Usage:
#   techweb-launch.sh --url "https://example.com" [--profile default] [--webapp-id ytmusic] [--title "YouTube Music"] [--gpu auto|accelerated|safe_gles|software] [--scale 2.5] [--ua mobile|desktop]
set -eu

# === Environment, User-Namespace Detection & CLI Arguments ===
# Probes unshare capabilities, resolves runtime/engine paths, and parses launcher flags.
PATH="/usr/sbin:/sbin:${PATH}"
export PATH

UNSHARE_RUN_ARGS="-U -r -m"
if unshare -U -c --keep-caps -m true >/dev/null 2>&1; then
    UNSHARE_RUN_ARGS="-U -c --keep-caps -m"
elif unshare -U -r --map-auto -m true >/dev/null 2>&1; then
    UNSHARE_RUN_ARGS="-U -r --map-auto -m"
fi

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
DATA_DIR="${HOME}/.local/share/harbour-tech-web"
if [ -f "${DATA_DIR}/runtime/engine/techweb-compositor.qml" ] && [ -f "${DATA_DIR}/runtime/engine/techweb-control-bridge.py" ]; then
    SCRIPT_DIR="${DATA_DIR}/runtime/engine"
fi
ENGINE_DIR="${DATA_DIR}/engine"
ROOTFS="${ENGINE_DIR}/rootfs"
PROFILES_DIR="${DATA_DIR}/profiles"
PROFILE_JSON="${DATA_DIR}/gpu_profile.json"
SETTINGS_JSON="${DATA_DIR}/settings.json"
WIDEVINE_HOST="${ENGINE_DIR}/widevine"
CRASH_STATE="${DATA_DIR}/gpu_crash_count"
LOG_FILE="${DATA_DIR}/engine_last.log"

URL=""
URL_EXPLICIT="false"
PROFILE_NAME="default"
WEBAPP_ID=""
TITLE="Tech-Web"
TITLE_EXPLICIT="false"
GPU_MODE="auto"
SCALE_FACTOR=""
UA_MODE="mobile"
UA_EXPLICIT="false"
WINDOW_W="1080"
WINDOW_H="2340"
ALLOW_UNSAFE_NO_SANDBOX="false"

while [ $# -gt 0 ]; do
    case "$1" in
        --url)               URL="${2:-$URL}"; URL_EXPLICIT="true"; shift 2 ;;
        --profile)           PROFILE_NAME="${2:-default}"; shift 2 ;;
        --webapp-id)         WEBAPP_ID="${2:-}"; shift 2 ;;
        --title)             TITLE="${2:-Tech-Web}"; TITLE_EXPLICIT="true"; shift 2 ;;
        --gpu)               GPU_MODE="${2:-auto}"; shift 2 ;;
        --scale)             SCALE_FACTOR="${2:-}"; shift 2 ;;
        --ua)                UA_MODE="${2:-mobile}"; UA_EXPLICIT="true"; shift 2 ;;
        --width)             WINDOW_W="${2:-1080}"; shift 2 ;;
        --height)            WINDOW_H="${2:-2340}"; shift 2 ;;
        --unsafe-no-sandbox) ALLOW_UNSAFE_NO_SANDBOX="true"; shift ;;
        *)                   shift ;;
    esac
done

mkdir -p "$DATA_DIR" "$PROFILES_DIR"

# Rotate engine_last.log once it exceeds 512 KB so logs stay readable and never fill user storage
if [ -f "$LOG_FILE" ]; then
    LOG_BYTES="$(wc -c < "$LOG_FILE" 2>/dev/null || echo 0)"
    if [ "${LOG_BYTES:-0}" -gt 524288 ]; then
        mv -f "$LOG_FILE" "${DATA_DIR}/engine_prev.log" 2>/dev/null || : > "$LOG_FILE"
    fi
fi
printf '\n=== Tech-Web launch %s profile=%s gpu=%s ua=%s ===\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date)" "$PROFILE_NAME" "$GPU_MODE" "$UA_MODE" >>"$LOG_FILE" 2>/dev/null || true

# Ensure WAYLAND_DISPLAY is populated when launched directly from Sailfish App Grid
if [ -z "${WAYLAND_DISPLAY:-}" ]; then
    if [ -S /run/display/wayland-0 ]; then
        WAYLAND_DISPLAY="../../display/wayland-0"
        export WAYLAND_DISPLAY
    elif [ -S "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/wayland-0" ]; then
        WAYLAND_DISPLAY="wayland-0"
        export WAYLAND_DISPLAY
    fi
fi

if [ ! -x "${ROOTFS}/usr/bin/chromium" ]; then
    echo "ERROR: Tech-Web Chromium engine is not installed yet. Run Install Engine inside Tech-Web." >&2
    exit 2
fi

# === Settings, Parental Policy & Locale Resolution ===
# Reads default search engine, viewport mode, enforced Child/Adult profile policy, Sailfish OS
# locale variables, and hardware-tuned GPU/viewport parameters from gpu_profile.json.
# Resolve configured default search engine home URL (Google is default) and default viewport mode (mobile)
SEARCH_HOME_URL="https://www.google.com"
eval "$(python3 - "$SETTINGS_JSON" "$UA_MODE" "$UA_EXPLICIT" << 'PY' 2>/dev/null || true
import json, os, shlex, sys
homes = {
    "google": "https://www.google.com",
    "duckduckgo": "https://duckduckgo.com",
    "startpage": "https://www.startpage.com",
    "brave": "https://search.brave.com",
    "ecosia": "https://www.ecosia.org",
    "qwant": "https://www.qwant.com",
    "bing": "https://www.bing.com",
}
sfile, cur_ua, ua_exp = sys.argv[1:4]
home = homes["google"]
ua_out = cur_ua if cur_ua in ("mobile", "desktop") else "mobile"
if os.path.isfile(sfile):
    try:
        s = json.load(open(sfile, "r", encoding="utf-8"))
        eid = str(s.get("searchEngine") or "").strip().lower()
        if eid in homes:
            home = homes[eid]
        if ua_exp != "true":
            saved_ua = str(s.get("defaultUa") or "").strip().lower()
            if saved_ua in ("mobile", "desktop"):
                ua_out = saved_ua
    except Exception:
        pass
print(f"SEARCH_HOME_URL={shlex.quote(home)}")
print(f"UA_MODE={shlex.quote(ua_out)}")
PY
)"
if [ -n "$WEBAPP_ID" ]; then
    # Resolve WebApp title/URL/UA safely from webapps.json (avoids shell/.desktop interpolation in shortcuts)
    eval "$(python3 - "${DATA_DIR}/webapps.json" "$WEBAPP_ID" "$URL" "$URL_EXPLICIT" "$TITLE" "$TITLE_EXPLICIT" "$UA_MODE" "$UA_EXPLICIT" << 'PY' 2>/dev/null || true
import json, os, re, shlex, sys
wfile, wid, cur_url, url_exp, cur_title, title_exp, cur_ua, ua_exp = sys.argv[1:9]
safe_wid = re.sub(r"[^a-z0-9-]+", "", (wid or "").lower())
out_url, out_url_exp = cur_url, url_exp
out_title = cur_title
out_ua, out_ua_exp = cur_ua, ua_exp
if safe_wid and os.path.isfile(wfile):
    try:
        apps = json.load(open(wfile, "r", encoding="utf-8"))
        if isinstance(apps, list):
            entry = next((a for a in apps if isinstance(a, dict) and str(a.get("id") or "") == safe_wid), None)
            if entry:
                if url_exp != "true":
                    u = str(entry.get("url") or "").strip()
                    if re.match(r"^https?://", u, re.I):
                        out_url = u
                        out_url_exp = "true"
                if title_exp != "true":
                    t = re.sub(r"[\x00-\x1f\x7f]+", " ", str(entry.get("name") or "")).strip()
                    if t:
                        out_title = t
                if ua_exp != "true":
                    uam = str(entry.get("ua") or "").strip().lower()
                    if uam in ("mobile", "desktop"):
                        out_ua = uam
                        out_ua_exp = "true"
    except Exception:
        pass
print(f"WEBAPP_ID={shlex.quote(safe_wid)}")
print(f"URL={shlex.quote(out_url)}")
print(f"URL_EXPLICIT={shlex.quote(out_url_exp)}")
print(f"TITLE={shlex.quote(out_title)}")
print(f"UA_MODE={shlex.quote(out_ua)}")
print(f"UA_EXPLICIT={shlex.quote(out_ua_exp)}")
PY
)"
fi

# Validate & sanitize URL strictly (http/https/about:blank only, no control chars or raw quotes/backslashes)
URL="$(python3 - "$URL" "$SEARCH_HOME_URL" << 'PY' 2>/dev/null || printf '%s' "$SEARCH_HOME_URL"
import re, sys, urllib.parse
raw, fallback = sys.argv[1], sys.argv[2]
s = re.sub(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+", "", raw or "").strip()
if s.lower() == "about:blank":
    print("about:blank")
    sys.exit(0)
try:
    p = urllib.parse.urlsplit(s)
except ValueError:
    print(fallback)
    sys.exit(0)
if p.scheme.lower() not in ("http", "https") or not p.hostname or any(c in p.netloc for c in (" ", "\\", '"', "'")):
    print(fallback)
    sys.exit(0)
# Percent-encode characters that could confuse downstream parsers while keeping valid URLs intact
safe_path = urllib.parse.quote(urllib.parse.unquote(p.path), safe="/:@!$&'()*+,;=-._~")
safe_query = urllib.parse.quote(urllib.parse.unquote(p.query), safe="=&/:@!$'()*+,;?-._~%")
safe_frag = urllib.parse.quote(urllib.parse.unquote(p.fragment), safe="/:@!$&'()*+,;=?-._~%")
print(urllib.parse.urlunsplit((p.scheme.lower(), p.netloc, safe_path, safe_query, safe_frag)))
PY
)"

# Enforce active Parental Control profile (child mode cannot be bypassed via --profile or WebApp shortcuts)
IS_CHILD_BOOL="false"
BLOCK_INTERNAL_BOOL="true"
eval "$(python3 - "$DATA_DIR" "$PROFILE_NAME" << 'PY' 2>/dev/null || true
import json, os, shlex, sys
data_dir, req_prof = sys.argv[1:3]
pol_path = os.path.join(data_dir, "parental_policy.json")
prof = req_prof or "default"
is_child = False
block_internal = True
if os.path.isfile(pol_path):
    try:
        pol = json.load(open(pol_path, "r", encoding="utf-8"))
        if isinstance(pol, dict):
            if pol.get("activeProfile") == "child":
                prof = "child"
                is_child = True
            block_internal = bool(pol.get("blockInternalPages", True))
    except Exception:
        pass
print(f"PROFILE_NAME={shlex.quote(prof)}")
print(f"IS_CHILD_BOOL={'true' if is_child else 'false'}")
print(f"BLOCK_INTERNAL_BOOL={'true' if block_internal else 'false'}")
PY
)"

# Share the active profile's authenticated session across Browser and WebApps, while keeping
# Adult (default) and Child (child) profiles strictly isolated on disk.
USER_DATA_HOST="${PROFILES_DIR}/${PROFILE_NAME}"
mkdir -p "$USER_DATA_HOST"

# Detect Sailfish OS system language (env vars -> ~/.config/locale.conf -> /etc/locale.conf)
eval "$(python3 - << 'PY'
import os, re, shlex

def detect_raw_locale():
    for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
        val = (os.environ.get(var) or "").strip()
        if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
            return val.split(":")[0].strip()
    for p in (os.path.expanduser("~/.config/locale.conf"), "/etc/locale.conf"):
        if os.path.isfile(p):
            try:
                for line in open(p, "r", encoding="utf-8", errors="ignore"):
                    line = line.strip()
                    for key in ("LC_ALL=", "LC_MESSAGES=", "LANG="):
                        if line.startswith(key):
                            val = line.split("=", 1)[1].strip().strip('"').strip("'")
                            if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
                                return val
            except OSError:
                pass
    return "en_US.UTF-8"

raw = detect_raw_locale()
base = re.split(r"[.@]", raw)[0]
parts = re.split(r"[_-]", base)
lang = (parts[0].lower() if parts and parts[0].isalpha() else "en")
region = (parts[1].upper() if len(parts) > 1 and len(parts[1]) == 2 and parts[1].isalpha() else "")
bcp47 = f"{lang}-{region}" if region else lang
posix_loc = f"{lang}_{region}.UTF-8" if region else f"{lang}.UTF-8"

langs = []
for item in (bcp47, lang, "en-US", "en"):
    if item and item not in langs:
        langs.append(item)
accept_langs = ",".join(langs)
lang_env = ":".join([f"{lang}_{region}" if region else lang, lang, "en_US", "en"])

print(f"RESOLVED_UI_LANG={shlex.quote(lang)}")
print(f"RESOLVED_BCP47={shlex.quote(bcp47)}")
print(f"RESOLVED_ACCEPT_LANGS={shlex.quote(accept_langs)}")
print(f"RESOLVED_POSIX_LOCALE={shlex.quote(posix_loc)}")
print(f"RESOLVED_LANGUAGE_ENV={shlex.quote(lang_env)}")
PY
)"

# Read computed hardware/GPU defaults from gpu_profile.json if available
eval "$(python3 - "$PROFILE_JSON" "$GPU_MODE" "$SCALE_FACTOR" "$WINDOW_W" "$WINDOW_H" << 'PY'
import json, os, shlex, sys
pfile, gpu_arg, scale_arg, w_arg, h_arg = sys.argv[1:6]
cfg = {}
if os.path.isfile(pfile):
    try:
        with open(pfile, "r", encoding="utf-8") as f:
            cfg = json.load(f)
    except Exception:
        cfg = {}
gpu = gpu_arg if gpu_arg and gpu_arg != "auto" else cfg.get("effectiveMode", "safe_gles")
scale = scale_arg if scale_arg else str(cfg.get("scaleFactor", "2.5"))
w = int(cfg.get("screenWidth", w_arg) or w_arg)
h = int(cfg.get("screenHeight", h_arg) or h_arg)
ui_scale = max(1, min(4, int(round(float(scale)))))
# Render Chromium at 2x Retina on 3x+ HiDPI screens (2.25x faster software raster + hardware Adreno upscale)
render_scale = 2 if ui_scale >= 2 else 1
# Chromium --kiosk (TYPE_NORMAL) enforces a 500 DIP minimum window width; start with
# matching aspect ratio (minus bottom 56 DIP nav bar) so initial paint has zero stretch.
dip_w = max(500, int(round(w / ui_scale)))
vp_px = max(240 * ui_scale, h - 56 * ui_scale)
dip_h = max(480, int(round(vp_px * (dip_w / max(1, w)))))
ram_mb = int(cfg.get("ramTotalMb", 4096))
renderer_limit = 2 if ram_mb < 3500 else (3 if ram_mb < 6000 else 5)
# V8 max-old-space-size is a ceiling (not pre-allocated); base on total RAM so heavy modern sites
# never hit artificial 256 MB V8 OOM crashes when another app temporarily uses memory.
js_heap = 512 if ram_mb < 3500 else (768 if ram_mb < 6000 else 1024)
# Scale per-renderer raster threads to CPU cores & RAM: give software compositing 4 threads on >=4 GB / 6+ core phones
cpu_cnt = os.cpu_count() or 4
if gpu == "software":
    raster_threads = 4 if (ram_mb >= 4000 and cpu_cnt >= 6) else (3 if (ram_mb >= 3500 and cpu_cnt >= 4) else 2)
else:
    raster_threads = 2 if ram_mb < 6000 else 3
disable_shm = False
try:
    if not os.access("/dev/shm", os.W_OK):
        disable_shm = True
    else:
        st_shm = os.statvfs("/dev/shm")
        shm_avail_mb = (st_shm.f_bavail * st_shm.f_frsize) // (1024 * 1024)
        tmp_avail_mb = shm_avail_mb
        try:
            st_tmp = os.statvfs("/tmp")
            tmp_avail_mb = (st_tmp.f_bavail * st_tmp.f_frsize) // (1024 * 1024)
        except OSError:
            pass
        if shm_avail_mb < 256 and tmp_avail_mb > shm_avail_mb:
            disable_shm = True
except OSError:
    disable_shm = True
print(f"RESOLVED_GPU={shlex.quote(gpu)}")
print(f"RESOLVED_SCALE={shlex.quote(scale)}")
print(f"RESOLVED_UI_SCALE={ui_scale}")
print(f"RESOLVED_RENDER_SCALE={render_scale}")
print(f"RESOLVED_W={dip_w}")
print(f"RESOLVED_H={dip_h}")
print(f"RENDERER_LIMIT={renderer_limit}")
print(f"JS_HEAP_MB={js_heap}")
print(f"RASTER_THREADS={raster_threads}")
print(f"DISABLE_DEV_SHM={'true' if disable_shm else 'false'}")
PY
)"

# === DNS Sync & Opt-In Widevine DRM Preparation ===
# Copies host DNS settings into the rootfs and prepares the read-only Widevine L3 bind mount
# when DRM playback is explicitly enabled in settings.json.
# Sync Sailfish OS DNS into rootfs before launch
rm -f "${ROOTFS}/etc/resolv.conf" 2>/dev/null || true
cp -L /etc/resolv.conf "${ROOTFS}/etc/resolv.conf" 2>/dev/null || true

# Resolve opt-in Widevine DRM (L3, sandboxed, read-only bind mount)
WIDEVINE_MOUNT_HOST=""
eval "$(python3 - "$SETTINGS_JSON" "$WIDEVINE_HOST" "$USER_DATA_HOST" << 'PY'
import json, os, re, shlex, sys
sfile, wv_dir, prof_dir = sys.argv[1:4]
enabled = False
if os.path.isfile(sfile):
    try:
        with open(sfile, "r", encoding="utf-8") as f:
            enabled = bool(json.load(f).get("drmEnabled", False))
    except Exception:
        enabled = False

mf = os.path.join(wv_dir, "manifest.json")
so = os.path.join(wv_dir, "_platform_specific", "linux_arm64", "libwidevinecdm.so")
ver = ""
if enabled and os.path.isfile(mf) and os.path.isfile(so):
    try:
        with open(mf, "r", encoding="utf-8") as f:
            v = str(json.load(f).get("version") or "").strip()
        if re.match(r"^[0-9]+(\.[0-9]+){1,4}$", v):
            ver = v
    except Exception:
        ver = ""

hint_dir = os.path.join(prof_dir, "WidevineCdm")
hint_file = os.path.join(hint_dir, "latest-component-updated-widevine-cdm")
if enabled and ver:
    try:
        os.makedirs(hint_dir, exist_ok=True)
        with open(hint_file, "w", encoding="utf-8") as f:
            json.dump({"LastBundledVersion": ver, "Path": "/usr/lib/chromium/WidevineCdm"}, f, separators=(",", ":"))
    except OSError:
        pass
    print(f"WIDEVINE_MOUNT_HOST={shlex.quote(wv_dir)}")
else:
    try:
        if os.path.exists(hint_file):
            os.unlink(hint_file)
    except OSError:
        pass
    print("WIDEVINE_MOUNT_HOST=''")
PY
)"

# === Per-Profile Isolation & Chromium Process Tree Cleanup ===
# Computes per-profile Wayland socket/PID paths and defines kill_chromium_tree() to cleanly
# terminate all processes inside the unshared mount namespace.
# Per-profile isolated Wayland socket & lifecycle management so WebApps (e.g. YouTube Music)
# can run in parallel with Browser, while re-launching the SAME profile cleanly foregrounds it.
SAFE_PROF="$(printf "%s" "$PROFILE_NAME" | tr -cd 'a-zA-Z0-9_-')"
[ -n "$SAFE_PROF" ] || SAFE_PROF="default"
SOCK_NAME="wayland-techweb-${SAFE_PROF}"
HOST_XDG_RT="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
PID_FILE="${DATA_DIR}/run-${SAFE_PROF}.pids"
NS_FILE="${DATA_DIR}/run-${SAFE_PROF}.mntns"
BRIDGE_INFO_FILE="${DATA_DIR}/bridge-${SAFE_PROF}.json"
COMP_QML="${DATA_DIR}/comp-${SAFE_PROF}.qml"
COMPOSITOR_PID=""
COMP_WATCHER_PID=""
BRIDGE_PID=""
CHROME_PID=""
COMP_PID_TMP="${DATA_DIR}/.comp-pid-$$"
CLEANUP_DONE=0
LAUNCHER_PID="$$"

kill_chromium_tree() {
    target_pid="${1:-}"
    ns_path="${2:-$NS_FILE}"
    python3 - "$target_pid" "$ns_path" << 'PY' 2>/dev/null || true
import os, signal, sys, time

raw_pid = sys.argv[1].strip() if len(sys.argv) > 1 else ""
ns_file = sys.argv[2].strip() if len(sys.argv) > 2 else ""
root_pid = int(raw_pid) if raw_pid.isdigit() else 0
my_uid = os.getuid()
me = os.getpid()

try:
    self_ns = os.readlink(f"/proc/{me}/ns/mnt")
except OSError:
    self_ns = ""

target_ns = ""
if root_pid > 0:
    try:
        ns = os.readlink(f"/proc/{root_pid}/ns/mnt")
        if ns and ns != self_ns:
            target_ns = ns
    except OSError:
        pass
if not target_ns and ns_file and os.path.isfile(ns_file):
    try:
        ns = open(ns_file, "r", encoding="utf-8").read().strip()
        if ns and ns != self_ns:
            target_ns = ns
    except OSError:
        pass

def collect_targets():
    found = set()
    parent_map = {}
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        if pid == me:
            continue
        try:
            if os.stat(f"/proc/{pid}").st_uid != my_uid:
                continue
        except OSError:
            continue
        if target_ns:
            try:
                if os.readlink(f"/proc/{pid}/ns/mnt") == target_ns:
                    found.add(pid)
            except OSError:
                pass
        if root_pid > 0:
            try:
                for line in open(f"/proc/{pid}/status", "r", encoding="utf-8", errors="ignore"):
                    if line.startswith("PPid:"):
                        parent_map[pid] = int(line.split()[1])
                        break
            except OSError:
                pass
    if root_pid > 0:
        if os.path.isdir(f"/proc/{root_pid}"):
            found.add(root_pid)
        children_of = {}
        for p, pp in parent_map.items():
            children_of.setdefault(pp, []).append(p)
        stack = [root_pid]
        while stack:
            cur = stack.pop()
            for ch in children_of.get(cur, ()):
                if ch not in found:
                    found.add(ch)
                    stack.append(ch)
    return found

targets = collect_targets()
if not targets:
    sys.exit(0)

if root_pid in targets:
    try:
        os.kill(root_pid, signal.SIGTERM)
    except OSError:
        pass
for pid in list(targets):
    if pid != root_pid:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    if not collect_targets():
        sys.exit(0)
    time.sleep(0.1)

for pid in collect_targets():
    try:
        os.kill(pid, signal.SIGKILL)
    except OSError:
        pass
PY
}

# === Single-Instance Session Reuse & Stale Cleanup ===
# Raises an already-running compositor window using the profile's authenticated session file,
# or cleans up orphaned PIDs, lock files, and Wayland sockets before starting fresh.
IS_WEBAPP_BOOL="false"
if [ -n "$WEBAPP_ID" ]; then
    IS_WEBAPP_BOOL="true"
fi

EXT_DIR="${DATA_DIR}/ext-${SAFE_PROF}"

if [ -f "$PID_FILE" ]; then
    ALIVE_COMP="$(sed -n '2p' "$PID_FILE" 2>/dev/null || true)"
    if [ -n "$ALIVE_COMP" ] && kill -0 "$ALIVE_COMP" 2>/dev/null && [ -S "${HOST_XDG_RT}/${SOCK_NAME}" ] && [ -f "$BRIDGE_INFO_FILE" ]; then
        REUSED="$(python3 - "$BRIDGE_INFO_FILE" "$URL" "$IS_WEBAPP_BOOL" "$URL_EXPLICIT" << 'PY'
import json, sys, urllib.request
info_path, url, is_wa, url_explicit = sys.argv[1], sys.argv[2], sys.argv[3] == "true", sys.argv[4] == "true"
try:
    info = json.load(open(info_path, "r", encoding="utf-8"))
    bport = int(info.get("port") or 0)
    token = str(info.get("qmlToken") or "")
    if bport <= 0 or not token:
        print("DEAD")
        sys.exit(0)
    base = f"http://127.0.0.1:{bport}"
    hdrs = {"X-TechWeb-Token": token, "Content-Type": "application/json"}
    req_st = urllib.request.Request(f"{base}/state", headers={"X-TechWeb-Token": token}, method="GET")
    st = json.loads(urllib.request.urlopen(req_st, timeout=1.5).read().decode())
    if not st.get("ok"):
        print("DEAD")
        sys.exit(0)
    req = urllib.request.Request(f"{base}/raise", data=b"{}", headers=hdrs, method="POST")
    urllib.request.urlopen(req, timeout=1.5).read()
    cur = str(st.get("url") or "")
    if url_explicit and url and (is_wa or url.rstrip("/") != cur.rstrip("/")):
        req2 = urllib.request.Request(f"{base}/open-app", data=json.dumps({"url": url}).encode(), headers=hdrs, method="POST")
        urllib.request.urlopen(req2, timeout=1.5).read()
    print("REUSED")
except Exception:
    print("DEAD")
PY
        )"
        if [ "$REUSED" = "REUSED" ]; then
            exit 0
        fi
    fi

    # Stale or unresponsive previous session -> clean up before fresh launch
    OLD_CHROME="$(sed -n '4p' "$PID_FILE" 2>/dev/null || true)"
    kill_chromium_tree "$OLD_CHROME" "$NS_FILE"
    while IFS= read -r old_pid; do
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            kill "$old_pid" 2>/dev/null || true
        fi
    done < "$PID_FILE"
    sleep 0.5
    while IFS= read -r old_pid; do
        if [ -n "$old_pid" ] && kill -0 "$old_pid" 2>/dev/null; then
            kill -9 "$old_pid" 2>/dev/null || true
        fi
    done < "$PID_FILE"
    rm -f "$PID_FILE" "$NS_FILE" "$BRIDGE_INFO_FILE"
fi
rm -f "${USER_DATA_HOST}/SingletonLock" "${USER_DATA_HOST}/SingletonCookie" "${USER_DATA_HOST}/SingletonSocket" 2>/dev/null || true
rm -f "${HOST_XDG_RT}/${SOCK_NAME}" "${HOST_XDG_RT}/${SOCK_NAME}.lock" "$BRIDGE_INFO_FILE" 2>/dev/null || true

# === Signal Cleanup, Authenticated Control Bridge, Extension Staging & Compositor Startup ===
# Generates per-session 256-bit QML/Extension tokens, binds an ephemeral loopback port,
# stages the read-only MV3 extension config, and launches the patched Qt 5.15 Wayland compositor.
cleanup() {
    [ "$CLEANUP_DONE" = "1" ] && return 0
    CLEANUP_DONE=1
    trap - EXIT INT TERM HUP
    kill_chromium_tree "$CHROME_PID" "$NS_FILE"
    if [ -n "$BRIDGE_PID" ]; then
        kill "$BRIDGE_PID" 2>/dev/null || true
    fi
    if [ -n "$COMPOSITOR_PID" ]; then
        kill "$COMPOSITOR_PID" 2>/dev/null || true
    fi
    if [ -n "$COMP_WATCHER_PID" ]; then
        kill "$COMP_WATCHER_PID" 2>/dev/null || true
    fi
    rm -f "$COMP_PID_TMP" 2>/dev/null || true
    if [ -f "$PID_FILE" ] && grep -qx "$$" "$PID_FILE" 2>/dev/null; then
        rm -f "$PID_FILE" "$NS_FILE" "$BRIDGE_INFO_FILE" "${HOST_XDG_RT}/${SOCK_NAME}" "${HOST_XDG_RT}/${SOCK_NAME}.lock" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'cleanup; exit 0' INT TERM HUP

eval "$(python3 - << 'PY'
import secrets, shlex
print(f"BRIDGE_QML_TOKEN={shlex.quote(secrets.token_urlsafe(32))}")
print(f"BRIDGE_EXT_TOKEN={shlex.quote(secrets.token_urlsafe(32))}")
PY
)"

BRIDGE_PORT="0"
# Start authenticated local loopback HTTP control bridge on an OS-assigned ephemeral port (no CDP!)
if [ -f "${SCRIPT_DIR}/techweb-control-bridge.py" ]; then
    TECHWEB_QML_TOKEN="$BRIDGE_QML_TOKEN" \
    TECHWEB_EXT_TOKEN="$BRIDGE_EXT_TOKEN" \
    TECHWEB_BRIDGE_INFO_FILE="$BRIDGE_INFO_FILE" \
    XDG_RUNTIME_DIR="${HOST_XDG_RT}" \
    DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${HOST_XDG_RT}/dbus/user_bus_socket}" \
        python3 "${SCRIPT_DIR}/techweb-control-bridge.py" "0" "$URL" "$TITLE" "$PROFILE_NAME" >>"$LOG_FILE" 2>&1 &
    BRIDGE_PID=$!

    # Wait up to 4s for bridge to bind its ephemeral port and write 0600 session metadata
    i=0
    while [ "$i" -lt 80 ]; do
        if [ -s "$BRIDGE_INFO_FILE" ]; then
            BRIDGE_PORT="$(python3 -c 'import json,sys; print(int(json.load(open(sys.argv[1])).get("port", 0)))' "$BRIDGE_INFO_FILE" 2>/dev/null || echo 0)"
            if [ "${BRIDGE_PORT:-0}" -gt 0 ]; then
                break
            fi
        fi
        sleep 0.05
        i=$((i + 1))
    done
fi

# Prepare per-profile MV3 control extension copy pointing to this session's ephemeral bridge + scoped EXT token
if [ -d "${SCRIPT_DIR}/techweb-control-ext" ]; then
    rm -rf "$EXT_DIR"
    mkdir -p "$EXT_DIR/_metadata"
    chmod 0700 "$EXT_DIR" 2>/dev/null || true
    cp -r "${SCRIPT_DIR}/techweb-control-ext/"* "$EXT_DIR/"
    python3 - "${EXT_DIR}/config.json" "$BRIDGE_PORT" "$BRIDGE_EXT_TOKEN" "$IS_CHILD_BOOL" "$BLOCK_INTERNAL_BOOL" "$SEARCH_HOME_URL" "$UA_MODE" << 'PY'
import json, os, sys
dst, bport, ext_tok, is_child, block_int, home_url, ua_mode = sys.argv[1:8]
payload = {
    "TECHWEB_BRIDGE_URL": f"http://127.0.0.1:{int(bport)}",
    "TECHWEB_BRIDGE_TOKEN": ext_tok,
    "TECHWEB_IS_CHILD": is_child == "true",
    "TECHWEB_BLOCK_INTERNAL": block_int == "true",
    "TECHWEB_HOME_URL": home_url,
    "TECHWEB_VIEWPORT_MODE": ua_mode,
}
fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, separators=(",", ":"))
PY
    # Keep MV3 manifest version in sync with VERSION and invalidate stale Service Worker ScriptCache
    # whenever extension JS/JSON code changes (config.json is loaded dynamically via fetch with no-store).
    python3 - "${EXT_DIR}" "${SCRIPT_DIR}/../VERSION" "${USER_DATA_HOST}" << 'PY' 2>/dev/null || true
import hashlib, json, os, re, shutil, sys
ext_dir, ver_path, prof_dir = sys.argv[1:4]
mf_path = os.path.join(ext_dir, "manifest.json")
if os.path.isfile(mf_path):
    data = json.load(open(mf_path, "r", encoding="utf-8"))
    nums = [0, 2, 3, 0]
    if os.path.isfile(ver_path):
        found = re.findall(r"[0-9]+", open(ver_path, "r", encoding="utf-8").read())
        for i in range(min(4, len(found))):
            nums[i] = min(65535, int(found[i]))
    data["version"] = ".".join(str(x) for x in nums)
    json.dump(data, open(mf_path, "w", encoding="utf-8"), indent=2)

h = hashlib.sha256()
for fname in sorted(os.listdir(ext_dir)):
    if fname == "config.json":
        continue
    fpath = os.path.join(ext_dir, fname)
    if os.path.isfile(fpath):
        h.update(fname.encode("utf-8"))
        h.update(open(fpath, "rb").read())
sig = h.hexdigest()
sig_file = os.path.join(prof_dir, ".techweb_ext_sig")
prev = open(sig_file, "r", encoding="utf-8").read().strip() if os.path.isfile(sig_file) else ""
if sig != prev:
    sw_dir = os.path.join(prof_dir, "Default", "Service Worker")
    for sub in ("ScriptCache", "Database"):
        p = os.path.join(sw_dir, sub)
        if os.path.isdir(p):
            shutil.rmtree(p, ignore_errors=True)
    with open(sig_file, "w", encoding="utf-8") as fh:
        fh.write(sig + "\n")
PY
fi

QML_VIEW_BIN="/opt/qt5/bin/qmlscene"
if [ -x /usr/bin/harbour-tech-web-view ]; then
    QML_VIEW_BIN="/usr/bin/harbour-tech-web-view"
fi

if [ -x "$QML_VIEW_BIN" ] && [ -f "${SCRIPT_DIR}/techweb-compositor.qml" ]; then
    python3 - "${SCRIPT_DIR}/techweb-compositor.qml" "$COMP_QML" "$SOCK_NAME" "$RESOLVED_UI_SCALE" "$RESOLVED_RENDER_SCALE" "$BRIDGE_PORT" "$BRIDGE_QML_TOKEN" "false" "$TITLE" "$URL" "$IS_CHILD_BOOL" "$RESOLVED_UI_LANG" "$UA_MODE" << 'PY'
import json, os, re, sys
src, dst, sock, scale, rscale, bport, qml_tok, is_wa, title, url, is_child, ui_lang, ua_mode = sys.argv[1:14]
txt = open(src, "r", encoding="utf-8").read()
txt = txt.replace('socketName: "wayland-techweb"', f'socketName: {json.dumps(sock)}')
txt = txt.replace('property int uiScale: 3', f'property int uiScale: {int(scale)}')
txt = txt.replace('property int renderScale: 2', f'property int renderScale: {int(rscale)}')
txt = txt.replace('property int bridgePort: 19222', f'property int bridgePort: {int(bport)}')
txt = txt.replace('property string bridgeToken: ""', f'property string bridgeToken: {json.dumps(qml_tok)}')
txt = txt.replace('property bool isWebApp: false', f'property bool isWebApp: {is_wa}')
txt = txt.replace('property bool isChildProfile: false', f'property bool isChildProfile: {is_child}')
txt = txt.replace('property string uiLang: "en"', f'property string uiLang: {json.dumps(ui_lang or "en")}')
txt = txt.replace('property string viewportMode: "mobile"', f'property string viewportMode: {json.dumps(ua_mode or "mobile")}')
txt = txt.replace('property string initialTitle: "Tech-Web"', f'property string initialTitle: {json.dumps(title or "Tech-Web")}')
# Use lambda replacement in re.sub so Python NEVER interprets backslash escapes inside json.dumps(url) (SEC-001)
safe_initial_url = f'property string initialUrl: {json.dumps(url)}'
txt = re.sub(r'property string initialUrl: "[^"]*"', lambda _m: safe_initial_url, txt, count=1)
fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write(txt)
PY

    OPT_QT5_QML="/opt/qt5/lib64/qt5/qml"
    [ -d "$OPT_QT5_QML" ] || OPT_QT5_QML="/opt/qt5/lib/qt5/qml"
    rm -f "$COMP_PID_TMP"
    (
        env -u QMLSCENE_DEVICE -u QT_QUICK_BACKEND -u QT_IM_MODULE \
            -u QT_WAYLAND_RESIZE_AFTER_SWAP -u QT_WAYLAND_COMPOSITOR_NO_THROTTLE \
            LD_LIBRARY_PATH="/opt/qt5/lib64:/opt/qt5/lib:${LD_LIBRARY_PATH:-}" \
            QML2_IMPORT_PATH="/opt/qt5/lib64/qt5/qml:/opt/qt5/lib/qt5/qml:/opt/qt5/qml" \
            QT_PLUGIN_PATH="/opt/qt5/lib64/qt5/plugins:/opt/qt5/lib/qt5/plugins:/opt/qt5/plugins" \
            QSG_RENDER_LOOP="basic" \
            QT_LOGGING_RULES="*.debug=false" \
            QT_QPA_PLATFORM="wayland" \
            QT_WAYLAND_SHELL_INTEGRATION="wl-shell" \
            QT_WAYLAND_DISABLE_WINDOWDECORATION="1" \
            WAYLAND_DISPLAY="${WAYLAND_DISPLAY:-../../display/wayland-0}" \
            "$QML_VIEW_BIN" \
                -I "$OPT_QT5_QML" \
                "$COMP_QML" \
                >>"$LOG_FILE" 2>&1 &
        c_pid=$!
        printf "%s\n" "$c_pid" > "$COMP_PID_TMP"
        wait "$c_pid" 2>/dev/null || true
        kill -TERM "$LAUNCHER_PID" 2>/dev/null || true
    ) &
    COMP_WATCHER_PID=$!
    i=0
    while [ "$i" -lt 100 ]; do
        if [ -s "$COMP_PID_TMP" ]; then
            COMPOSITOR_PID="$(cat "$COMP_PID_TMP" 2>/dev/null || true)"
            [ -n "$COMPOSITOR_PID" ] && break
        fi
        sleep 0.02
        i=$((i + 1))
    done
    rm -f "$COMP_PID_TMP" 2>/dev/null || true
    printf "%s\n%s\n%s\n" "$$" "$COMPOSITOR_PID" "$BRIDGE_PID" > "$PID_FILE"
    # Wait up to 4s for compositor socket
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16; do
        [ -S "${HOST_XDG_RT}/${SOCK_NAME}" ] && break
        sleep 0.25
    done
fi

# === Isolated Chromium Execution & Automatic GPU Fallback ===
# Syncs Chromium profile preferences, launches Chromium inside an unshared pivot_root/chroot
# sandbox, and automatically steps down accelerated -> safe_gles -> software on early crashes.
run_chromium_once() {
    mode="$1"
    if [ "$UA_MODE" = "mobile" ]; then
        ua_str="Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36"
    else
        ua_str="Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"
    fi

    USE_PIVOT=0
    if command -v pivot_root >/dev/null 2>&1; then
        USE_PIVOT=1
    fi

    AUTOPLAY_POLICY="document-user-activation-required"
    if [ "$IS_WEBAPP_BOOL" = "true" ]; then
        AUTOPLAY_POLICY="no-user-gesture-required"
    fi

    set -- \
        "--ozone-platform=wayland" \
        "--lang=${RESOLVED_BCP47}" \
        "--accept-lang=${RESOLVED_ACCEPT_LANGS}" \
        "--enable-features=UseOzonePlatform,OverlayScrollbar,MediaSessionService,IntensiveWakeUpThrottling,QuickIntensiveWakeUpThrottlingAfterLoading" \
        "--disable-features=Translate,OptimizationHints,MediaRouter,DialMediaRouteProvider,InterestFeedContentSuggestions,OnDeviceModel,AutofillServerCommunication" \
        "--disable-background-networking" \
        "--disable-component-update" \
        "--disable-domain-reliability" \
        "--disable-sync" \
        "--disk-cache-size=52428800" \
        "--media-cache-size=33554432" \
        "--enable-viewport" \
        "--enable-smooth-scrolling" \
        "--num-raster-threads=${RASTER_THREADS:-2}" \
        "--touch-events=enabled" \
        "--window-size=${RESOLVED_W},${RESOLVED_H}" \
        "--user-data-dir=/techweb-profile" \
        "--no-first-run" \
        "--no-default-browser-check" \
        "--disable-session-crashed-bubble" \
        "--hide-crash-restore-bubble" \
        "--disable-notifications" \
        "--autoplay-policy=${AUTOPLAY_POLICY}" \
        "--renderer-process-limit=${RENDERER_LIMIT}" \
        "--js-flags=--max-old-space-size=${JS_HEAP_MB}" \
        "--user-agent=${ua_str}" \
        "--class=harbour-tech-web"

    if [ "${DISABLE_DEV_SHM:-false}" = "true" ] || [ ! -w /dev/shm ]; then
        set -- "$@" "--disable-dev-shm-usage"
    fi

    if [ "$USE_PIVOT" -ne 1 ]; then
        if [ "$ALLOW_UNSAFE_NO_SANDBOX" = "true" ]; then
            echo "WARNING: pivot_root unavailable; launching with explicit --unsafe-no-sandbox." >>"$LOG_FILE"
            set -- "$@" "--no-sandbox"
        else
            echo "ERROR: pivot_root is required to run Chromium sandboxed (pass --unsafe-no-sandbox only for debugging)." >&2
            echo "ERROR: pivot_root missing; refusing silent --no-sandbox fallback." >>"$LOG_FILE"
            return 3
        fi
    fi

    if [ -f "${EXT_DIR}/manifest.json" ]; then
        set -- "$@" "--load-extension=/techweb-ext"
    fi

    case "$mode" in
        accelerated)
            set -- "$@" \
                "--use-gl=egl" \
                "--enable-gpu-rasterization" \
                "--enable-zero-copy" \
                "--ignore-gpu-blocklist" \
                "--enable-accelerated-video-decode"
            ;;
        safe_gles)
            set -- "$@" \
                "--use-gl=angle" \
                "--use-angle=gles-egl" \
                "--disable-gpu-vsync" \
                "--disable-zero-copy"
            ;;
        software|*)
            set -- "$@" \
                "--disable-gpu" \
                "--disable-gpu-compositing"
            ;;
    esac

    # Run Chromium in frameless --kiosk mode so both single-tab and multi-tab sessions
    # (chrome.tabs.create / target="_blank") stay inside one edge-to-edge mobile viewport
    # with zero desktop tab strip, zero URL/bookmarks bar, zero min/max/close buttons,
    # and without triggering Chromium's "Press Esc to exit full screen" banner.
    set -- "$@" "--kiosk" "--" "${URL}"

    target_sock="${SOCK_NAME}"
    target_sock_host="${HOST_XDG_RT}/${SOCK_NAME}"
    if [ ! -S "$target_sock_host" ]; then
        # Direct host socket fallback (mount ONLY the single socket file, never all of /run/display)
        target_sock="wayland-0"
        if [ -S "${HOST_XDG_RT}/wayland-0" ]; then
            target_sock_host="${HOST_XDG_RT}/wayland-0"
        elif [ -S "/run/display/wayland-0" ]; then
            target_sock_host="/run/display/wayland-0"
        fi
    fi

    # Sync Chromium profile Accept-Language, Mobile default zoom (1.30x ~= 385 CSS px), and site permissions
    python3 - "$USER_DATA_HOST" "$RESOLVED_ACCEPT_LANGS" "$SETTINGS_JSON" "$UA_MODE" << 'PY'
import json, os, sys
prof_dir, accept_langs, settings_file, ua_mode = sys.argv[1:5]
def_dir = os.path.join(prof_dir, "Default")
pref_path = os.path.join(def_dir, "Preferences")
try:
    os.makedirs(def_dir, exist_ok=True)
    data = {}
    if os.path.isfile(pref_path):
        with open(pref_path, "r", encoding="utf-8") as f:
            data = json.load(f)
    if not isinstance(data, dict):
        data = {}
    changed = False
    intl = data.get("intl")
    if not isinstance(intl, dict):
        intl = {}
        data["intl"] = intl
    if intl.get("accept_languages") != accept_langs or intl.get("selected_languages") != accept_langs:
        intl["accept_languages"] = accept_langs
        intl["selected_languages"] = accept_langs
        changed = True

    perms = {"geolocation": 3, "media_stream_camera": 3, "media_stream_mic": 3, "sensors": 2, "notifications": 2, "clipboard": 3}
    if os.path.isfile(settings_file):
        try:
            saved = json.load(open(settings_file, "r", encoding="utf-8")).get("sitePermissions")
            if isinstance(saved, dict):
                for k in perms:
                    if k in saved and int(saved[k]) in (1, 2, 3):
                        perms[k] = int(saved[k])
        except Exception:
            pass
    prof = data.get("profile")
    if not isinstance(prof, dict):
        prof = {}
        data["profile"] = prof
    if prof.get("exit_type") != "Normal":
        prof["exit_type"] = "Normal"
        changed = True
    if prof.get("exited_cleanly") is not True:
        prof["exited_cleanly"] = True
        changed = True
    dcs = prof.get("default_content_setting_values")
    if not isinstance(dcs, dict):
        dcs = {}
        prof["default_content_setting_values"] = dcs
    for k, v in perms.items():
        if dcs.get(k) != v:
            dcs[k] = v
            changed = True

    bbar = data.get("bookmark_bar")
    if not isinstance(bbar, dict):
        bbar = {}
        data["bookmark_bar"] = bbar
    if bbar.get("show_on_all_tabs") is not False:
        bbar["show_on_all_tabs"] = False
        changed = True

    browser_pref = data.get("browser")
    if not isinstance(browser_pref, dict):
        browser_pref = {}
        data["browser"] = browser_pref
    if browser_pref.get("custom_chrome_frame") is not False:
        browser_pref["custom_chrome_frame"] = False
        changed = True

    # In Mobile Mode, set Chromium default zoom to ~1.30x (log_1.2(1.30) = 1.438) so the 500 DIP
    # kiosk window presents a true ~385 CSS px smartphone viewport right from the first paint!
    target_zoom_lvl = 1.438 if ua_mode == "mobile" else 0.0
    part = data.get("partition")
    if not isinstance(part, dict):
        part = {}
        data["partition"] = part
    dzl = part.get("default_zoom_level")
    if not isinstance(dzl, dict):
        dzl = {}
        part["default_zoom_level"] = dzl
    if abs(float(dzl.get("x", -999.0)) - target_zoom_lvl) > 0.01:
        dzl["x"] = target_zoom_lvl
        changed = True

    # Block external xdg-open protocol prompts for Android app deep-link schemes (TikTok snssdk1233://, intent://, etc.)
    ph = data.get("protocol_handler")
    if not isinstance(ph, dict):
        ph = {}
        data["protocol_handler"] = ph
    excl = ph.get("excluded_schemes")
    if not isinstance(excl, dict):
        excl = {}
        ph["excluded_schemes"] = excl
    for scheme in ("snssdk1233", "tiktok", "musically", "intent", "market"):
        if excl.get(scheme) is not True:
            excl[scheme] = True
            changed = True

    if changed or not os.path.isfile(pref_path):
        tmp = pref_path + ".twtmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
        os.replace(tmp, pref_path)
except Exception:
    pass
PY

    unshare ${UNSHARE_RUN_ARGS} /bin/sh -c '
        set -e
        PATH=/usr/sbin:/sbin:/usr/bin:/bin
        ROOTFS="$1"; HOST_RT="$2"; PROF="$3"; SOCK="$4"; SOCK_HOST="$5"; EXT="$6"; PIVOT="$7"; WV="$8"; LOC_POSIX="$9"; LOC_ENV="${10}"; shift 10
        mount --make-rprivate / 2>/dev/null || true
        mkdir -p "$ROOTFS/oldroot" "$ROOTFS/techweb-profile" "$ROOTFS/techweb-ext" "$ROOTFS/run/techweb-rt" "$ROOTFS/run/techweb-rt/pulse" "$ROOTFS/tmp"
        if [ "$PIVOT" = "1" ]; then
            mount --bind "$ROOTFS" "$ROOTFS"
        fi
        mount --rbind /proc "$ROOTFS/proc" 2>/dev/null || mount -t proc proc "$ROOTFS/proc" || true
        mount --rbind /sys "$ROOTFS/sys" 2>/dev/null || true
        mount --rbind /dev "$ROOTFS/dev" 2>/dev/null || true
        # Isolated per-container tmpfs instead of host /tmp
        mount -t tmpfs -o nodev,nosuid,size=128m tmpfs "$ROOTFS/tmp" 2>/dev/null || chmod 1777 "$ROOTFS/tmp" 2>/dev/null || true
        mount --bind "$PROF" "$ROOTFS/techweb-profile"
        if [ -d "$EXT" ]; then
            mount --bind "$EXT" "$ROOTFS/techweb-ext"
            mount -o remount,bind,ro "$ROOTFS/techweb-ext" 2>/dev/null || true
            # Allow Chromium DNR to write its compiled flatbuffer index ONLY under _metadata (noexec tmpfs),
            # keeping all extension JS/JSON/CSS files strictly read-only (EROFS).
            if [ -d "$ROOTFS/techweb-ext/_metadata" ]; then
                mount -t tmpfs -o mode=0700,nodev,nosuid,noexec,size=4m tmpfs "$ROOTFS/techweb-ext/_metadata" 2>/dev/null || true
            fi
        fi
        if [ -n "$WV" ] && [ -d "$WV" ]; then
            mkdir -p "$ROOTFS/usr/lib/chromium/WidevineCdm"
            mount --bind "$WV" "$ROOTFS/usr/lib/chromium/WidevineCdm"
            mount -o remount,bind,ro "$ROOTFS/usr/lib/chromium/WidevineCdm" 2>/dev/null || true
        fi
        # Minimal isolated runtime dir: bind-mount ONLY the single Wayland & PulseAudio sockets
        # (never expose host D-Bus, /run/display, or unrelated $XDG_RUNTIME_DIR sockets);
        # 128m tmpfs ensures HiDPI Wayland wl_shm framebuffers never hit ENOSPC.
        mount -t tmpfs -o mode=0700,nodev,nosuid,noexec,size=128m tmpfs "$ROOTFS/run/techweb-rt" 2>/dev/null || chmod 0700 "$ROOTFS/run/techweb-rt" 2>/dev/null || true
        mkdir -p "$ROOTFS/run/techweb-rt/pulse"
        if [ -S "$SOCK_HOST" ]; then
            : > "$ROOTFS/run/techweb-rt/$SOCK"
            mount --bind "$SOCK_HOST" "$ROOTFS/run/techweb-rt/$SOCK"
        fi
        if [ -S "$HOST_RT/pulse/native" ]; then
            : > "$ROOTFS/run/techweb-rt/pulse/native"
            mount --bind "$HOST_RT/pulse/native" "$ROOTFS/run/techweb-rt/pulse/native" 2>/dev/null || true
        fi
        CHROMIUM_BIN="/usr/lib/chromium/chromium"
        [ -x "$ROOTFS$CHROMIUM_BIN" ] || CHROMIUM_BIN="/usr/bin/chromium"
        if [ "$PIVOT" = "1" ]; then
            cd "$ROOTFS"
            pivot_root . oldroot
            umount -l /oldroot 2>/dev/null || true
            exec /usr/bin/env -i \
                HOME=/techweb-profile \
                PATH=/usr/local/bin:/usr/bin:/bin \
                FONTCONFIG_PATH=/etc/fonts \
                FONTCONFIG_FILE=/etc/fonts/fonts.conf \
                XDG_RUNTIME_DIR=/run/techweb-rt \
                WAYLAND_DISPLAY="$SOCK" \
                PULSE_SERVER="unix:/run/techweb-rt/pulse/native" \
                LANG="$LOC_POSIX" \
                LC_MESSAGES="$LOC_POSIX" \
                LANGUAGE="$LOC_ENV" \
                "$CHROMIUM_BIN" "$@"
        else
            exec chroot "$ROOTFS" /usr/bin/env -i \
                HOME=/techweb-profile \
                PATH=/usr/local/bin:/usr/bin:/bin \
                FONTCONFIG_PATH=/etc/fonts \
                FONTCONFIG_FILE=/etc/fonts/fonts.conf \
                XDG_RUNTIME_DIR=/run/techweb-rt \
                WAYLAND_DISPLAY="$SOCK" \
                PULSE_SERVER="unix:/run/techweb-rt/pulse/native" \
                LANG="$LOC_POSIX" \
                LC_MESSAGES="$LOC_POSIX" \
                LANGUAGE="$LOC_ENV" \
                "$CHROMIUM_BIN" "$@"
        fi
    ' _ "$ROOTFS" "$HOST_XDG_RT" "$USER_DATA_HOST" "$target_sock" "$target_sock_host" "$EXT_DIR" "$USE_PIVOT" "$WIDEVINE_MOUNT_HOST" "$RESOLVED_POSIX_LOCALE" "$RESOLVED_LANGUAGE_ENV" "$@" >>"$LOG_FILE" 2>&1 &
    CHROME_PID=$!
    printf "%s\n" "$CHROME_PID" >> "$PID_FILE"
    rm -f "$NS_FILE"
    (
        self_ns="$(readlink "/proc/${LAUNCHER_PID}/ns/mnt" 2>/dev/null || true)"
        n=0
        while [ "$n" -lt 40 ]; do
            c_ns="$(readlink "/proc/${CHROME_PID}/ns/mnt" 2>/dev/null || true)"
            if [ -n "$c_ns" ] && [ "$c_ns" != "$self_ns" ]; then
                printf "%s\n" "$c_ns" > "$NS_FILE"
                break
            fi
            kill -0 "$CHROME_PID" 2>/dev/null || break
            sleep 0.05
            n=$((n + 1))
        done
    ) &
    wait "$CHROME_PID"
    local_rc=$?
    kill_chromium_tree "$CHROME_PID" "$NS_FILE"
    CHROME_PID=""
    return "$local_rc"
}

START_TS="$(date +%s)"
set +e
run_chromium_once "$RESOLVED_GPU"
RC=$?
set -e
ELAPSED=$(( $(date +%s) - START_TS ))

# Automatic GPU crash recovery: ONLY step down if compositor is STILL alive
if [ "$RC" -ne 0 ] && [ "$ELAPSED" -lt 6 ] && [ -n "$COMPOSITOR_PID" ] && kill -0 "$COMPOSITOR_PID" 2>/dev/null; then
    if [ "$RESOLVED_GPU" = "accelerated" ]; then
        echo "Tech-Web: accelerated GPU exited early (rc=$RC, ${ELAPSED}s); falling back to safe_gles" >>"$LOG_FILE"
        echo "1" > "$CRASH_STATE"
        run_chromium_once "safe_gles" || { [ -n "$COMPOSITOR_PID" ] && kill -0 "$COMPOSITOR_PID" 2>/dev/null && run_chromium_once "software"; }
    elif [ "$RESOLVED_GPU" = "safe_gles" ]; then
        echo "Tech-Web: safe_gles exited early (rc=$RC, ${ELAPSED}s); falling back to software" >>"$LOG_FILE"
        echo "2" > "$CRASH_STATE"
        run_chromium_once "software"
    fi
else
    rm -f "$CRASH_STATE" 2>/dev/null || true
fi
