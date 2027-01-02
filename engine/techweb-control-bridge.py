#!/usr/bin/env python3
# Local loopback HTTP control bridge linking Tech-Web's Qt Wayland compositor, MV3 browser
# extension, Sailfish Maliit keyboard, GeoClue/sensorfwd sensors, OTP handoff, and Parental Control.
"""techweb-control-bridge.py - Clean local HTTP bridge between Tech-Web QML compositor
and the built-in Tech-Web MV3 control extension (zero --remote-debugging-port needed).

Binds strictly to 127.0.0.1.
"""

from __future__ import annotations

import atexit
import hmac
import html
from html.parser import HTMLParser
import http.server
import importlib.util
import json
import os
import re
import secrets
import shutil
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any, Dict, List, Optional, Set, Tuple

# === Constants, OTP Handoff & Calendar Inbox Paths ===
# Defines package IDs, SMS OTP validation limits, and Tech-Calendar draft handoff paths.
# Immutable Tech Suite package identifier — DO NOT CHANGE across releases
TECH_APP_ID = "tech.web.com.pl"

OTP_HANDOFF_PATH = os.path.expanduser("~/.local/share/harbour-tech-message/otp_handoff.json")
OTP_HANDOFF_LEGACY_PATH = os.path.expanduser("~/.local/share/harbour-fishmessage/otp_handoff.json")
OTP_HANDOFF_PATHS = (OTP_HANDOFF_PATH, OTP_HANDOFF_LEGACY_PATH)
OTP_MAX_BYTES = 512
OTP_MAX_TTL_SECONDS = 120
_OTP_STRICT_RE = re.compile(r"^[0-9]{4,8}$")
_OTP_SENDER_CLEAN_RE = re.compile(r"[^A-Za-z0-9 ._-]+")

CALENDAR_INBOX_DIR = Path.home() / "Documents" / ".techsuite"
CALENDAR_INBOX_FILE = CALENDAR_INBOX_DIR / "calendar_draft.json"
CALENDAR_INBOX_TTL = 300
_GCAL_DT_RE = re.compile(r"^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$")
_CAL_CTRL_RE = re.compile(r"[\x00-\x1f\x7f]+")


# === Tech-Calendar Event Parsing & Dispatch ===
# Converts Google Calendar URLs or detected webpage events into TechSuite v1 draft payloads
# and dispatches them to Tech-Calendar via Session D-Bus or an atomic inbox file fallback.
def _sailfish_session_env() -> Dict[str, str]:
    env = dict(os.environ)
    uid = os.getuid()
    rt = env.get("XDG_RUNTIME_DIR") or f"/run/user/{uid}"
    env["XDG_RUNTIME_DIR"] = rt
    if not env.get("WAYLAND_DISPLAY"):
        env["WAYLAND_DISPLAY"] = "../../display/wayland-0" if os.path.exists("/run/display/wayland-0") else "wayland-0"
    if not env.get("DBUS_SESSION_BUS_ADDRESS"):
        env["DBUS_SESSION_BUS_ADDRESS"] = f"unix:path={rt}/dbus/user_bus_socket"
    return env


_BIDI_AND_CTRL_RE = re.compile(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")
_MULTILINE_CTRL_RE = re.compile(r"[\x00-\x09\x0b-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")
_EXT_ORIGIN_RE = re.compile(r"^chrome-extension://[a-z]{4,32}$")
_URL_GUARD_MOD = None
_URL_GUARD_TRIED = False


def _load_url_guard():
    global _URL_GUARD_MOD, _URL_GUARD_TRIED
    if _URL_GUARD_TRIED:
        return _URL_GUARD_MOD
    _URL_GUARD_TRIED = True
    here = Path(__file__).resolve().parent
    candidates = [
        Path.home() / ".local" / "share" / "harbour-tech-web" / "runtime" / "python" / "url_guard.py",
        Path("/usr/share/harbour-tech-web/python/url_guard.py"),
        here.parent / "python" / "url_guard.py",
    ]
    for cand in candidates:
        if cand.is_file():
            try:
                spec = importlib.util.spec_from_file_location("techweb_url_guard", str(cand))
                if spec and spec.loader:
                    mod = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(mod)
                    _URL_GUARD_MOD = mod
                    return mod
            except Exception:
                continue
    return None


def _safe_http_url(raw: Any, max_len: int = 1000) -> str:
    ug = _load_url_guard()
    if ug is not None:
        return ug.sanitize_http_url(str(raw or ""), max_len=max_len)
    s = _BIDI_AND_CTRL_RE.sub("", str(raw or "")).strip()
    try:
        p = urllib.parse.urlsplit(s)
        if p.scheme.lower() in ("http", "https") and p.hostname and not any(c in p.netloc for c in (" ", "\\")):
            return s[:max_len]
    except ValueError:
        pass
    return ""


_HTML_TAG_RE = re.compile(r"<[^>]*>")
_MULTI_SPACE_RE = re.compile(r"\s+")
_MULTI_NL_RE = re.compile(r"\n{3,}")


def _clean_single(val: Any, max_len: int = 200) -> str:
    raw = html.unescape(str(val or ""))
    raw = _HTML_TAG_RE.sub(" ", raw)
    s = _BIDI_AND_CTRL_RE.sub(" ", raw)
    return _MULTI_SPACE_RE.sub(" ", s).strip()[:max_len]


def _clean_multiline(val: Any, max_len: int = 3000) -> str:
    raw = html.unescape(str(val or ""))
    raw = _HTML_TAG_RE.sub(" ", raw)
    raw = raw.replace("\r\n", "\n").replace("\r", "\n")
    s = _MULTILINE_CTRL_RE.sub("", raw)
    s = _MULTI_NL_RE.sub("\n\n", s).strip()
    return s[:max_len]


def _gcal_stamp_to_iso(token: str) -> Tuple[str, bool]:
    m = _GCAL_DT_RE.fullmatch(str(token or "").strip())
    if not m:
        return ("", False)
    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
    try:
        if m.group(4) is None:
            datetime(y, mo, d)
            return (f"{y:04d}-{mo:02d}-{d:02d}", True)
        hh, mm, ss = int(m.group(4)), int(m.group(5)), int(m.group(6) or 0)
        datetime(y, mo, d, hh, mm, ss)
    except ValueError:
        return ("", False)
    if m.group(7) == "Z":
        return (f"{y:04d}-{mo:02d}-{d:02d}T{hh:02d}:{mm:02d}:{ss:02d}Z", False)
    return (f"{y:04d}-{mo:02d}-{d:02d}T{hh:02d}:{mm:02d}:{ss:02d}", False)


def parse_google_calendar_url(gcal_url: str, fallback_url: str = "", source_label: str = "") -> Dict[str, Any]:
    """Parse a Google Calendar render template URL into a TechSuite calendar.draft_event v1 payload."""
    parsed = urllib.parse.urlparse(str(gcal_url or ""))
    is_valid_gcal = (
        parsed.scheme.lower() == "https"
        and (parsed.hostname or "").lower() == "calendar.google.com"
    )
    qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=False) if is_valid_gcal else {}

    def _q(k: str) -> str:
        vals = qs.get(k)
        return vals[0] if vals else ""

    title = _clean_single(_q("text"), 180)
    location = _clean_single(_q("location"), 260)
    details = _clean_multiline(_q("details"), 3000)
    dates_raw = _q("dates")
    start_iso = ""
    end_iso = ""
    all_day = False
    if "/" in dates_raw:
        s_tok, e_tok = dates_raw.split("/", 1)
        start_iso, s_date_only = _gcal_stamp_to_iso(s_tok)
        end_iso, e_date_only = _gcal_stamp_to_iso(e_tok)
        all_day = s_date_only
        if all_day and e_date_only and start_iso and end_iso and end_iso > start_iso:
            try:
                ed = datetime.strptime(end_iso, "%Y-%m-%d").date() - timedelta(days=1)
                end_iso = ed.strftime("%Y-%m-%d")
            except ValueError:
                pass
    elif dates_raw:
        start_iso, all_day = _gcal_stamp_to_iso(dates_raw)

    safe_ref = _safe_http_url(fallback_url, 1000) or (_safe_http_url(gcal_url, 1000) if is_valid_gcal else "")
    payload: Dict[str, Any] = {
        "v": 1,
        "action": "calendar.draft_event",
        "sourceApp": "tech-web",
        "sourceLabel": _clean_single(source_label or "Google Calendar", 80),
        "title": title or "Web Event",
        "location": location,
        "description": details,
        "allDay": all_day,
        "sourceRef": {"url": safe_ref},
    }
    if start_iso:
        payload["startIso"] = start_iso
    if end_iso:
        payload["endIso"] = end_iso
    return payload


def build_web_calendar_draft(raw: Dict[str, Any]) -> Dict[str, Any]:
    """Build a TechSuite calendar.draft_event (v1) payload from detected event or webpage."""
    ev = raw.get("detectedEvent") if isinstance(raw.get("detectedEvent"), dict) else None
    if ev is None and isinstance(raw.get("event"), dict):
        ev = raw["event"]

    page_url = _safe_http_url(raw.get("url") or raw.get("pageUrl") or "", 1000)
    page_title = _clean_single(raw.get("title") or "", 180)
    host = _clean_single(raw.get("host") or "", 80)
    if not host and page_url:
        try:
            host = urllib.parse.urlparse(page_url).hostname or ""
            host = re.sub(r"^www\.", "", host)
        except Exception:
            host = ""

    if ev and ev.get("kind") == "gcal" and ev.get("gcalUrl"):
        gcal_cand = str(ev["gcalUrl"])
        gp = urllib.parse.urlparse(gcal_cand)
        if gp.scheme.lower() == "https" and (gp.hostname or "").lower() == "calendar.google.com":
            return parse_google_calendar_url(gcal_cand, fallback_url=page_url, source_label=str(ev.get("sourceLabel") or host))

    if ev and ev.get("title"):
        ev_url = _safe_http_url(ev.get("url") or "", 1000) or page_url
        payload: Dict[str, Any] = {
            "v": 1,
            "action": "calendar.draft_event",
            "sourceApp": "tech-web",
            "sourceLabel": _clean_single(ev.get("sourceLabel") or host or "Tech-Web", 80),
            "title": _clean_single(ev.get("title"), 180),
            "location": _clean_single(ev.get("location"), 260),
            "description": _clean_multiline(ev.get("description") or "", 3000),
            "sourceRef": {"url": ev_url},
        }
        if ev.get("startIso"):
            payload["startIso"] = _clean_single(ev.get("startIso"), 64)
        if ev.get("endIso"):
            payload["endIso"] = _clean_single(ev.get("endIso"), 64)
        return payload

    selection = _clean_multiline(raw.get("selection") or "", 2000)
    desc_parts = []
    if selection:
        desc_parts.append(selection)
    if page_url:
        desc_parts.append(page_url)
    return {
        "v": 1,
        "action": "calendar.draft_event",
        "sourceApp": "tech-web",
        "sourceLabel": host or "Tech-Web",
        "title": page_title or host or "Web Page",
        "location": "",
        "description": "\n\n".join(desc_parts)[:3500],
        "sourceRef": {"url": page_url},
    }


def _write_calendar_inbox(payload: Dict[str, Any]) -> Tuple[bool, str]:
    try:
        CALENDAR_INBOX_DIR.mkdir(parents=True, exist_ok=True)
        if os.path.islink(str(CALENDAR_INBOX_FILE)):
            return (False, "unsafe_symlink")
        enriched = dict(payload)
        enriched["ts"] = int(time.time())
        enriched["ttl"] = CALENDAR_INBOX_TTL
        raw_bytes = json.dumps(enriched, separators=(",", ":"), ensure_ascii=False).encode("utf-8")
        tmp_path = CALENDAR_INBOX_DIR / f".calendar_draft.{os.getpid()}.tmp"
        if os.path.islink(str(tmp_path)):
            os.unlink(str(tmp_path))
        fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            os.write(fd, raw_bytes)
            os.fsync(fd)
        finally:
            os.close(fd)
        os.chmod(str(tmp_path), 0o600)
        os.replace(str(tmp_path), str(CALENDAR_INBOX_FILE))
        return (True, "")
    except OSError as exc:
        return (False, str(exc))


def dispatch_to_tech_calendar(payload: Dict[str, Any]) -> Dict[str, Any]:
    """Dispatch a calendar.draft_event v1 payload to Tech-Calendar via Session D-Bus or inbox fallback."""
    env = _sailfish_session_env()
    payload_json = json.dumps(payload, separators=(",", ":"), ensure_ascii=False)

    if shutil.which("dbus-send") is not None:
        try:
            proc = subprocess.run(
                [
                    "dbus-send",
                    "--session",
                    "--type=method_call",
                    "--print-reply",
                    "--dest=org.techsuite.Calendar",
                    "/calendar",
                    "org.techsuite.Calendar.draftEvent",
                    f"string:{payload_json}",
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            if proc.returncode == 0:
                return {"ok": True, "transport": "dbus", "title": payload.get("title", "")}
        except Exception:
            pass

    ok, err = _write_calendar_inbox(payload)
    if not ok:
        return {"ok": False, "error": err or "calendar_dispatch_failed"}

    # Try launching Tech-Calendar directly so the user immediately sees the draft
    try:
        if shutil.which("sailjail") and os.path.isfile("/usr/share/applications/harbour-tech-calendar.desktop"):
            subprocess.Popen(
                ["sailjail", "-p", "harbour-tech-calendar.desktop", "--", "sailfish-qml", "harbour-tech-calendar"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
        elif shutil.which("sailfish-qml"):
            subprocess.Popen(
                ["sailfish-qml", "harbour-tech-calendar"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
    except Exception:
        pass
    return {"ok": True, "transport": "inbox", "title": payload.get("title", "")}


# === SMS OTP Handoff Validation ===
# Reads and strictly validates one-time passcodes written by Tech-Message, rejecting symlinks,
# foreign UIDs, expired TTLs, and non-numeric payloads.
def _unlink_otp_safely(path: Optional[str] = None) -> None:
    targets = (path,) if path else OTP_HANDOFF_PATHS
    for p in targets:
        try:
            if os.path.lexists(p):
                os.unlink(p)
        except OSError:
            pass


def read_validated_otp() -> Optional[Dict[str, Any]]:
    """Read and strictly validate Tech-Message OTP handoff (defense-in-depth).

    Rejects symlinks, foreign UIDs, oversized files, expired TTLs, and ANY
    character outside ^[0-9]{4,8}$.
    """
    for otp_path in OTP_HANDOFF_PATHS:
        try:
            st = os.lstat(otp_path)
        except OSError:
            continue

        # Reject symlinks, special files, foreign owners, or oversized payloads
        if not stat.S_ISREG(st.st_mode) or stat.S_ISLNK(st.st_mode):
            continue
        if st.st_uid != os.getuid():
            continue
        if st.st_size <= 0 or st.st_size > OTP_MAX_BYTES:
            _unlink_otp_safely(otp_path)
            continue

        try:
            with open(otp_path, "rb") as f:
                raw = f.read(OTP_MAX_BYTES + 1)
            if len(raw) > OTP_MAX_BYTES:
                _unlink_otp_safely(otp_path)
                continue
            data = json.loads(raw.decode("ascii"))
        except Exception:
            _unlink_otp_safely(otp_path)
            continue

        if not isinstance(data, dict) or data.get("v") != 1:
            _unlink_otp_safely(otp_path)
            continue

        code = data.get("code")
        if not isinstance(code, str) or not _OTP_STRICT_RE.fullmatch(code):
            _unlink_otp_safely(otp_path)
            continue

        try:
            ts = int(data.get("ts") or 0)
            ttl = min(OTP_MAX_TTL_SECONDS, max(10, int(data.get("ttl") or OTP_MAX_TTL_SECONDS)))
        except Exception:
            _unlink_otp_safely(otp_path)
            continue

        now = int(time.time())
        age = now - ts
        if age < -10 or age > ttl:
            _unlink_otp_safely(otp_path)
            continue

        sender = _OTP_SENDER_CLEAN_RE.sub("", str(data.get("sender") or "")).strip()[:24] or "SMS"
        return {
            "code": code,
            "sender": sender,
            "ts": ts,
            "remainingSec": max(0, ttl - max(0, age)),
        }
    return None


# === Dynamic Bookmarks & Search Engine Loaders ===
# Loads bookmarks_store.py and search_engines.py from runtime overrides or system installs
# and normalizes omnibox URL/search input.
_SEARCH_MOD: Any = None
_BOOKMARKS_MOD: Any = None


def _load_bookmarks_store():
    global _BOOKMARKS_MOD
    if _BOOKMARKS_MOD is not None:
        return _BOOKMARKS_MOD
    here = Path(__file__).resolve().parent
    candidates = [
        Path.home() / ".local" / "share" / "harbour-tech-web" / "runtime" / "python" / "bookmarks_store.py",
        Path("/usr/share/harbour-tech-web/python/bookmarks_store.py"),
        here.parent / "python" / "bookmarks_store.py",
    ]
    for cand in candidates:
        if cand.is_file():
            try:
                spec = importlib.util.spec_from_file_location("techweb_bookmarks_store", str(cand))
                if spec and spec.loader:
                    mod = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(mod)
                    _BOOKMARKS_MOD = mod
                    return mod
            except Exception:
                continue
    return None


def _load_search_engines():
    global _SEARCH_MOD
    if _SEARCH_MOD is not None:
        return _SEARCH_MOD
    here = Path(__file__).resolve().parent
    candidates = [
        Path.home() / ".local" / "share" / "harbour-tech-web" / "runtime" / "python" / "search_engines.py",
        Path("/usr/share/harbour-tech-web/python/search_engines.py"),
        here.parent / "python" / "search_engines.py",
    ]
    for cand in candidates:
        if cand.is_file():
            try:
                spec = importlib.util.spec_from_file_location("techweb_search_engines", str(cand))
                if spec and spec.loader:
                    mod = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(mod)
                    _SEARCH_MOD = mod
                    return mod
            except Exception:
                continue
    return None


def _normalize_url(raw: str) -> str:
    se = _load_search_engines()
    if se is not None:
        return se.normalize_url(raw)
    s = _BIDI_AND_CTRL_RE.sub("", str(raw or "")).strip()
    if not s:
        return "https://www.google.com"
    if s.lower() == "about:blank":
        return "about:blank"
    safe = _safe_http_url(s, 2048)
    if safe:
        return safe
    if ":" not in s and " " not in s and "." in s and "\\" not in s:
        cand = _safe_http_url("https://" + s, 2048)
        if cand:
            return cand
    return "https://www.google.com/search?q=" + urllib.parse.quote_plus(s)


# === Shared Bridge State, OTP Watcher & Update Checker ===
# Maintains thread-safe UI snapshots, command queues, focus/IM/long-press/calendar events,
# and background workers for OTP detection and GitHub release checks.
class ControlState:
    def __init__(self, initial_url: str = "", initial_title: str = "Tech-Web") -> None:
        self.lock = threading.Lock()
        self.cmd_cond = threading.Condition(self.lock)
        self.ui_cond = threading.Condition(self.lock)
        self.ui_ver = 1
        self.commands: List[Dict[str, Any]] = []
        self.state: Dict[str, Any] = {
            "ok": True,
            "url": initial_url,
            "title": initial_title,
            "canGoBack": True,
            "canGoForward": False,
            "tabs": [],
            "raiseSeq": 0,
        }
        self.focus: Dict[str, Any] = {
            "ok": True,
            "focused": False,
            "placeholder": "",
            "isPassword": False,
            "seq": 0,
        }
        self._last_otp_sig = ""
        self._otp_cached: Dict[str, Any] = {"ok": True, "hasOtp": False, "code": "", "sender": ""}
        self._cal_cached: Dict[str, Any] = {"ok": True, "hasEvent": False, "title": "", "sub": "", "raw": None}
        self._upd_cached: Dict[str, Any] = {"ok": True, "hasUpdate": False, "currentVersion": "", "latestVersion": "", "channel": "stable"}
        self._lp_cached: Dict[str, Any] = {"ok": True, "seq": 0, "url": "", "title": "", "isLink": False}
        self._im_available: bool = False
        self._im_area: Dict[str, Any] = {"visible": False, "x": 0, "y": 0, "width": 0, "height": 0}
        self._im_seq: int = 0
        self._im_events: List[Dict[str, Any]] = []
        self._recent_history: List[Dict[str, Any]] = []
        threading.Thread(target=self._otp_watcher_loop, daemon=True).start()
        threading.Thread(target=self._update_check_worker, daemon=True).start()

    def _notify_ui_locked(self) -> None:
        self.ui_ver += 1
        self.ui_cond.notify_all()

    def _parse_ver(self, v: str) -> Tuple[int, int, int, int, int]:
        s = (v or "").strip().lstrip("vV")
        main_part, _, pre_part = s.partition("-")
        nums = [int(x) for x in re.findall(r"\d+", main_part)[:3]]
        while len(nums) < 3:
            nums.append(0)
        if pre_part:
            pre_nums = [int(x) for x in re.findall(r"\d+", pre_part)]
            return (nums[0], nums[1], nums[2], 0, pre_nums[0] if pre_nums else 0)
        return (nums[0], nums[1], nums[2], 1, 0)

    def set_update_channel(self, channel: str) -> Dict[str, Any]:
        ch = "alpha" if str(channel or "").strip().lower() == "alpha" else "stable"
        data_dir = Path.home() / ".local" / "share" / "harbour-tech-web"
        try:
            data_dir.mkdir(parents=True, exist_ok=True)
            (data_dir / "update_channel").write_text(ch + "\n", encoding="utf-8")
            meta = data_dir / "update_check.json"
            if meta.is_file():
                meta.unlink()
        except OSError:
            pass
        with self.lock:
            self._upd_cached = {
                "ok": True,
                "hasUpdate": False,
                "currentVersion": str(self._upd_cached.get("currentVersion") or ""),
                "latestVersion": "",
                "channel": ch,
            }
            self._notify_ui_locked()
        threading.Thread(target=self._update_check_worker, args=(0.0,), daemon=True).start()
        return {"ok": True, "channel": ch}

    def _update_check_worker(self, delay: float = 3.5) -> None:
        """One-shot lightweight background GitHub check so the browser drawer shows available updates."""
        if delay > 0:
            time.sleep(delay)
        try:
            data_dir = Path.home() / ".local" / "share" / "harbour-tech-web"
            cur = ""
            for vp in (
                data_dir / "runtime" / "VERSION",
                Path("/usr/share/harbour-tech-web/VERSION"),
                Path(__file__).resolve().parent.parent / "VERSION",
            ):
                if vp.is_file():
                    cur = vp.read_text(encoding="utf-8", errors="ignore").strip()
                    if cur:
                        break
            cur = cur or "0.1.0"
            ch_file = data_dir / "update_channel"
            channel = "alpha" if "-alpha" in cur.lower() else "stable"
            if ch_file.is_file():
                raw_ch = ch_file.read_text(encoding="utf-8", errors="ignore").strip().lower()
                if raw_ch in ("stable", "alpha"):
                    channel = raw_ch
            repo = "ihusky02/Tech-Web-alpha" if channel == "alpha" else "ihusky02/Tech-Web"
            api_url = (
                f"https://api.github.com/repos/{repo}/releases?per_page=5"
                if channel == "alpha"
                else f"https://api.github.com/repos/{repo}/releases/latest"
            )
            req = urllib.request.Request(
                api_url,
                headers={"Accept": "application/vnd.github+json", "User-Agent": f"Tech-Web/{cur}"},
            )
            with urllib.request.urlopen(req, timeout=8) as resp:
                raw_data = json.loads(resp.read(131072).decode("utf-8", errors="replace"))
            if isinstance(raw_data, list):
                valid = [r for r in raw_data if isinstance(r, dict) and not r.get("draft")]
                rel = valid[0] if valid else {}
            else:
                rel = raw_data if isinstance(raw_data, dict) else {}
            tag = str(rel.get("tag_name") or "").strip()
            latest = tag.lstrip("vV") if tag else cur
            ch_switch = bool(tag) and (("-alpha" in cur.lower()) != (channel == "alpha")) and (latest != cur.lstrip("vV"))
            has_upd = bool(tag) and ((self._parse_ver(tag) > self._parse_ver(cur)) or ch_switch)
            with self.lock:
                self._upd_cached = {
                    "ok": True,
                    "hasUpdate": has_upd,
                    "currentVersion": cur,
                    "latestVersion": latest,
                    "channel": channel,
                }
                self._notify_ui_locked()
        except Exception:
            pass

    def _otp_watcher_loop(self) -> None:
        """Watch Tech-Message OTP file off the UI thread and wake long-poll immediately on change."""
        while True:
            try:
                otp = read_validated_otp()
                if otp:
                    sig = f"{otp['code']}|{otp['sender']}|{otp['ts']}"
                    obj: Dict[str, Any] = {"ok": True, "hasOtp": True, **otp}
                else:
                    sig = ""
                    obj = {"ok": True, "hasOtp": False, "code": "", "sender": ""}
                with self.lock:
                    if sig != self._last_otp_sig:
                        self._last_otp_sig = sig
                        self._otp_cached = obj
                        self._notify_ui_locked()
            except Exception:
                pass
            time.sleep(1.0)

    def wait_ui_snapshot(self, since_ver: int, timeout: float = 25.0) -> Dict[str, Any]:
        with self.ui_cond:
            if since_ver >= self.ui_ver:
                self.ui_cond.wait(timeout=timeout)
            return {
                "ok": True,
                "ver": self.ui_ver,
                "state": dict(self.state),
                "focus": dict(self.focus),
                "otp": dict(self._otp_cached),
                "calendar": {
                    "ok": True,
                    "hasEvent": bool(self._cal_cached.get("hasEvent")),
                    "title": str(self._cal_cached.get("title") or ""),
                    "sub": str(self._cal_cached.get("sub") or ""),
                },
                "update": dict(self._upd_cached),
                "longpress": dict(self._lp_cached),
                "im": {
                    "ok": True,
                    "available": self._im_available,
                    "visible": bool(self._im_area.get("visible")),
                    "height": int(self._im_area.get("height") or 0),
                    "events": list(self._im_events),
                },
            }

    def set_im_available(self, avail: bool) -> None:
        with self.lock:
            self._im_available = bool(avail)
            self._notify_ui_locked()

    def update_im_area(self, x: int, y: int, w: int, h: int) -> None:
        with self.lock:
            self._im_area = {"visible": h > 0, "x": x, "y": y, "width": w, "height": h}
            self._notify_ui_locked()

    def push_im_event(self, ev: Dict[str, Any]) -> Dict[str, Any]:
        with self.lock:
            self._im_seq += 1
            item = dict(ev)
            item["seq"] = self._im_seq
            self._im_events.append(item)
            if len(self._im_events) > 48:
                self._im_events = self._im_events[-48:]
            self._notify_ui_locked()
            return item

    def push_longpress(self, data: Dict[str, Any]) -> Dict[str, Any]:
        url = _clean_single(data.get("url") or "", 1000)
        title = _clean_single(data.get("title") or "", 120)
        is_link = bool(data.get("isLink"))
        with self.lock:
            nxt = int(self._lp_cached.get("seq") or 0) + 1
            self._lp_cached = {
                "ok": True,
                "seq": nxt,
                "url": url,
                "title": title,
                "isLink": is_link,
            }
            self._notify_ui_locked()
            return dict(self._lp_cached)

    def update_calendar_event(self, data: Dict[str, Any]) -> None:
        with self.lock:
            if data.get("hasEvent") and isinstance(data.get("event"), dict) and data["event"].get("title"):
                ev = data["event"]
                title = _clean_single(ev.get("title"), 100)
                sub_parts = []
                if ev.get("startIso"):
                    sub_parts.append(_clean_single(ev.get("startIso"), 16).replace("T", " "))
                if ev.get("sourceLabel"):
                    sub_parts.append(_clean_single(ev.get("sourceLabel"), 40))
                self._cal_cached = {
                    "ok": True,
                    "hasEvent": True,
                    "title": title,
                    "sub": " • ".join(sub_parts),
                    "raw": {"event": ev, "pageUrl": str(data.get("pageUrl") or "")},
                }
            else:
                self._cal_cached = {"ok": True, "hasEvent": False, "title": "", "sub": "", "raw": None}
            self._notify_ui_locked()

    def pop_calendar_event(self) -> Optional[Dict[str, Any]]:
        with self.lock:
            raw = self._cal_cached.get("raw")
            self._cal_cached = {"ok": True, "hasEvent": False, "title": "", "sub": "", "raw": None}
            self._notify_ui_locked()
            return raw if isinstance(raw, dict) else None

    def clear_otp_cache(self) -> None:
        with self.lock:
            self._last_otp_sig = ""
            self._otp_cached = {"ok": True, "hasOtp": False, "code": "", "sender": ""}
            self._notify_ui_locked()

    def push_command(self, cmd: Dict[str, Any]) -> None:
        with self.cmd_cond:
            self.commands.append(cmd)
            if len(self.commands) > 64:
                self.commands = self.commands[-64:]
            self.cmd_cond.notify_all()

    def poll_commands(self, timeout: float = 15.0) -> List[Dict[str, Any]]:
        with self.cmd_cond:
            if not self.commands:
                self.cmd_cond.wait(timeout=timeout)
            out = list(self.commands)
            self.commands.clear()
            return out

    def update_state(self, data: Dict[str, Any]) -> None:
        with self.lock:
            new_url = str(data.get("url") or self.state.get("url") or "")
            new_title = str(data.get("title") or self.state.get("title") or "Tech-Web")
            self.state = {
                "ok": True,
                "url": new_url,
                "title": new_title,
                "canGoBack": bool(data.get("canGoBack", True)),
                "canGoForward": bool(data.get("canGoForward", False)),
                "tabs": data.get("tabs") if isinstance(data.get("tabs"), list) else [],
                "raiseSeq": int(self.state.get("raiseSeq") or 0),
            }
            if new_url.startswith(("http://", "https://")):
                trimmed_url = new_url[:512]
                trimmed_title = (new_title or new_url)[:160]
                if not (self._recent_history and self._recent_history[0].get("url") == trimmed_url and self._recent_history[0].get("title") == trimmed_title):
                    now_ts = int(time.time())
                    self._recent_history = [h for h in self._recent_history if h.get("url") != trimmed_url]
                    self._recent_history.insert(0, {
                        "url": trimmed_url,
                        "title": trimmed_title,
                        "visitedAt": now_ts,
                    })
                    if len(self._recent_history) > 100:
                        self._recent_history = self._recent_history[:100]
            self._notify_ui_locked()

    def get_recent_history(self) -> List[Dict[str, Any]]:
        with self.lock:
            return [dict(item) for item in self._recent_history]

    def clear_recent_history(self) -> None:
        with self.lock:
            self._recent_history.clear()

    def bump_raise(self) -> int:
        with self.lock:
            nxt = int(self.state.get("raiseSeq") or 0) + 1
            self.state["raiseSeq"] = nxt
            self._notify_ui_locked()
            return nxt

    def update_focus(self, data: Dict[str, Any]) -> None:
        with self.lock:
            seq = int(self.focus.get("seq") or 0) + 1
            self.focus = {
                "ok": True,
                "focused": bool(data.get("focused")),
                "placeholder": str(data.get("placeholder") or "")[:60],
                "isPassword": bool(data.get("isPassword")),
                "seq": seq,
            }
            self._notify_ui_locked()

    def get_state(self) -> Dict[str, Any]:
        with self.lock:
            return dict(self.state)

    def get_focus(self) -> Dict[str, Any]:
        with self.lock:
            return dict(self.focus)


# === Renderer Power Management ===
# Tracks Tech-Web renderer PIDs and safely resumes any paused renderers while leaving active
# background throttling to Chromium's native IntensiveWakeUpThrottling.
class RendererPowerManager:
    """Safely freezes/resumes ONLY Tech-Web web-page renderer processes while minimized.

    Never touches Tech-Music, never touches Chromium's MV3 extension service worker,
    and skips freezing if Tech-Web is actively playing audio via PulseAudio.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._frozen_pids: Set[int] = set()
        self._enabled = True

    def _collect_techweb_tree(self) -> tuple:
        my_uid = os.getuid()
        parent_map: Dict[int, int] = {}
        cmd_map: Dict[int, str] = {}
        root_browsers: Set[int] = set()

        for entry in os.listdir("/proc"):
            if not entry.isdigit():
                continue
            pid = int(entry)
            try:
                st = os.stat(f"/proc/{pid}")
                if st.st_uid != my_uid:
                    continue
                cmd = open(f"/proc/{pid}/cmdline", "rb").read().replace(b"\x00", b" ").decode("utf-8", "replace").strip()
                if not cmd:
                    continue
                ppid = 0
                for line in open(f"/proc/{pid}/status", "r", encoding="utf-8", errors="ignore"):
                    if line.startswith("PPid:"):
                        ppid = int(line.split()[1])
                        break
                parent_map[pid] = ppid
                cmd_map[pid] = cmd
                if "chromium" in cmd and "--user-data-dir=/techweb-profile" in cmd and "--type=" not in cmd:
                    root_browsers.add(pid)
            except OSError:
                continue

        # Collect all descendants of Tech-Web's browser PIDs
        children_of: Dict[int, List[int]] = {}
        for pid, ppid in parent_map.items():
            children_of.setdefault(ppid, []).append(pid)

        tree_pids: Set[int] = set(root_browsers)
        stack = list(root_browsers)
        while stack:
            cur = stack.pop()
            for ch in children_of.get(cur, ()):
                if ch not in tree_pids:
                    tree_pids.add(ch)
                    stack.append(ch)

        page_renderers: List[int] = []
        for pid in tree_pids:
            cmd = cmd_map.get(pid, "")
            if "--type=renderer" in cmd and "--extension-process" not in cmd:
                page_renderers.append(pid)
        return tree_pids, page_renderers

    def _has_active_audio(self, tree_pids: Set[int]) -> bool:
        if not tree_pids:
            return False
        try:
            res = subprocess.run(
                ["pactl", "list", "sink-inputs"],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                timeout=1.5,
                check=False,
            )
            if res.returncode != 0:
                return False
            blocks = res.stdout.decode("utf-8", errors="replace").split("Sink Input #")[1:]
            for blk in blocks:
                if "Corked: no" not in blk:
                    continue
                m = re.search(r'application\.process\.id\s*=\s*"(\d+)"', blk)
                if m and int(m.group(1)) in tree_pids:
                    return True
        except Exception:
            pass
        return False

    def sleep_renderers(self) -> Dict[str, Any]:
        # Disabled: SIGSTOP on Chromium renderers can deadlock Mojo IPC / Wayland frame commits
        # when returning from Sailfish OS wl-shell cover/lockscreen. Background throttling is
        # handled safely by Chromium's native IntensiveWakeUpThrottling instead.
        return {"ok": True, "frozenCount": 0, "skipped": "native_throttling"}

    def wake_renderers(self, force_scan: bool = False) -> Dict[str, Any]:
        with self._lock:
            if not self._frozen_pids and not force_scan:
                return {"ok": True, "resumedCount": 0}
            resumed = 0
            targets = set(self._frozen_pids)
            if force_scan:
                try:
                    _tree, live_renderers = self._collect_techweb_tree()
                    targets.update(live_renderers)
                except Exception:
                    pass
            for pid in targets:
                try:
                    os.kill(pid, signal.SIGCONT)
                    resumed += 1
                except OSError:
                    pass
            self._frozen_pids.clear()
            return {"ok": True, "resumedCount": resumed}


# === Sailfish Sensors, Parental Control & Maliit Integration ===
# Dynamically loads sensor, parental-control, and Maliit keyboard modules, plus helpers for
# opening TechApps Settings and scheduling profile relaunches.
def _load_sailfish_sensors():
    try:
        mod_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "techweb-sailfish-sensors.py")
        if os.path.isfile(mod_path):
            spec = importlib.util.spec_from_file_location("techweb_sailfish_sensors", mod_path)
            if spec and spec.loader:
                mod = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(mod)
                return mod.SailfishSensorBridge()
    except Exception:
        pass
    return None


def _load_parental_core():
    here = Path(__file__).resolve().parent
    candidates = [
        Path.home() / ".local" / "share" / "harbour-tech-web" / "runtime" / "python" / "parental_core.py",
        Path("/usr/share/harbour-tech-web/python/parental_core.py"),
        here.parent / "python" / "parental_core.py",
    ]
    for cand in candidates:
        if cand.is_file():
            try:
                spec = importlib.util.spec_from_file_location("techweb_parental_core", str(cand))
                if spec and spec.loader:
                    mod = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(mod)
                    return mod
            except Exception:
                continue
    return None


def _chromium_history_path(profile_slug: str = "default") -> Path:
    safe_prof = "child" if profile_slug == "child" else "default"
    return Path.home() / ".local" / "share" / "harbour-tech-web" / "profiles" / safe_prof / "Default" / "History"


def _read_chromium_history_entries(profile_slug: str = "default", limit: int = 80) -> List[Dict[str, Any]]:
    """Safely read Chromium's SQLite History DB via an isolated temp copy so Chromium is never locked."""
    hist_path = _chromium_history_path(profile_slug)
    if not hist_path.is_file():
        return []
    out: List[Dict[str, Any]] = []
    tmp_dir = ""
    try:
        tmp_dir = tempfile.mkdtemp(prefix="techweb-hist-")
        snap = Path(tmp_dir) / "History"
        shutil.copy2(str(hist_path), str(snap))
        for suffix in ("-wal", "-shm"):
            side = Path(str(hist_path) + suffix)
            if side.is_file():
                try:
                    shutil.copy2(str(side), str(snap) + suffix)
                except OSError:
                    pass
        conn = sqlite3.connect(f"file:{snap}?mode=ro", uri=True, timeout=0.5)
        try:
            cur = conn.execute(
                "SELECT url, title, last_visit_time FROM urls "
                "WHERE url LIKE 'http://%' OR url LIKE 'https://%' "
                "ORDER BY last_visit_time DESC LIMIT ?",
                (max(1, min(int(limit), 200)),),
            )
            for url, title, chrome_us in cur.fetchall():
                u = str(url or "").strip()
                if not u:
                    continue
                unix_ts = max(0, int((int(chrome_us or 0) / 1_000_000) - 11644473600))
                out.append({
                    "url": u[:512],
                    "title": (str(title or "").strip() or u)[:160],
                    "visitedAt": unix_ts,
                })
        finally:
            conn.close()
    except Exception:
        pass
    finally:
        if tmp_dir:
            shutil.rmtree(tmp_dir, ignore_errors=True)
    return out


def _merge_history_entries(recent: List[Dict[str, Any]], disk: List[Dict[str, Any]], limit: int = 80) -> List[Dict[str, Any]]:
    by_url: Dict[str, Dict[str, Any]] = {}
    for item in recent + disk:
        u = str(item.get("url") or "").strip()
        if not u.startswith(("http://", "https://")):
            continue
        ts = int(item.get("visitedAt") or 0)
        prev = by_url.get(u)
        if prev is None or ts > int(prev.get("visitedAt") or 0):
            by_url[u] = {
                "url": u,
                "title": (str(item.get("title") or "").strip() or u)[:160],
                "visitedAt": ts,
            }
    merged = sorted(by_url.values(), key=lambda x: int(x.get("visitedAt") or 0), reverse=True)
    return merged[:limit]


def _clear_chromium_history(profile_slug: str = "default") -> bool:
    hist_path = _chromium_history_path(profile_slug)
    if not hist_path.is_file():
        return True
    try:
        conn = sqlite3.connect(str(hist_path), timeout=0.5)
        try:
            conn.execute("DELETE FROM visits")
            conn.execute("DELETE FROM urls")
            conn.commit()
            return True
        finally:
            conn.close()
    except Exception:
        return False


class _NetscapeBookmarkParser(HTMLParser):
    """Lightweight stdlib parser for Netscape Bookmark HTML exports (Chrome/Firefox/Safari)."""

    def __init__(self) -> None:
        super().__init__()
        self.items: List[Dict[str, str]] = []
        self._folder_stack: List[str] = []
        self._pending_folder: str = ""
        self._in_h3: bool = False
        self._h3_buf: List[str] = []
        self._in_a: bool = False
        self._a_href: str = ""
        self._a_buf: List[str] = []

    def handle_starttag(self, tag: str, attrs: List[Tuple[str, Optional[str]]]) -> None:
        t = tag.lower()
        if t == "dl":
            if self._pending_folder:
                self._folder_stack.append(self._pending_folder)
                self._pending_folder = ""
            else:
                self._folder_stack.append("")
        elif t == "h3":
            self._in_h3 = True
            self._h3_buf = []
        elif t == "a":
            href = ""
            for k, v in attrs:
                if k.lower() == "href" and v:
                    href = _safe_http_url(v, 512)
                    break
            if href:
                self._in_a = True
                self._a_href = href
                self._a_buf = []

    def handle_endtag(self, tag: str) -> None:
        t = tag.lower()
        if t == "h3" and self._in_h3:
            self._in_h3 = False
            name = "".join(self._h3_buf).strip()
            if name.lower() in ("bookmarks bar", "bookmarks menu", "other bookmarks", "mobile bookmarks", "tech-web bookmarks"):
                name = ""
            self._pending_folder = name[:48]
        elif t == "a" and self._in_a:
            self._in_a = False
            title = "".join(self._a_buf).strip() or self._a_href
            folder = next((f for f in reversed(self._folder_stack) if f), "")
            self.items.append({"title": title[:120], "url": self._a_href[:512], "folder": folder})
            self._a_href = ""
        elif t == "dl" and self._folder_stack:
            self._folder_stack.pop()

    def handle_data(self, data: str) -> None:
        if self._in_h3:
            self._h3_buf.append(data)
        elif self._in_a:
            self._a_buf.append(data)


def _export_bookmarks_netscape_html(bs_mod: Any, out_dir: Optional[Path] = None) -> Dict[str, Any]:
    tree = bs_mod.get_bookmarks_tree() if bs_mod is not None else {"folders": [], "rootBookmarks": [], "folderBookmarks": {}}
    target_dir = out_dir or (Path.home() / "Downloads")
    target_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    out_path = target_dir / f"tech-web-bookmarks-{stamp}.html"

    lines = [
        "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
        '<META HTTP-EQUIV="Content-Type" CONTENT="text/html; charset=UTF-8">',
        "<TITLE>Tech-Web Bookmarks</TITLE>",
        "<H1>Tech-Web Bookmarks</H1>",
        "<DL><p>",
    ]
    count = 0
    for bm in tree.get("rootBookmarks") or []:
        u = _safe_http_url(bm.get("url") or "", 1024)
        if not u:
            continue
        title = html.escape(_clean_single(bm.get("title") or u, 160), quote=True)
        lines.append(f'    <DT><A HREF="{html.escape(u, quote=True)}">{title}</A>')
        count += 1

    folder_map = tree.get("folderBookmarks") or {}
    for fld in tree.get("folders") or []:
        fname = _clean_single(fld.get("name") if isinstance(fld, dict) else fld, 64)
        if not fname:
            continue
        lines.append(f"    <DT><H3>{html.escape(fname, quote=True)}</H3>")
        lines.append("    <DL><p>")
        for bm in folder_map.get(fname) or []:
            u = _safe_http_url(bm.get("url") or "", 1024)
            if not u:
                continue
            title = html.escape(_clean_single(bm.get("title") or u, 160), quote=True)
            lines.append(f'        <DT><A HREF="{html.escape(u, quote=True)}">{title}</A>')
            count += 1
        lines.append("    </DL><p>")
    lines.append("</DL><p>")

    tmp_path = out_path.with_suffix(".html.tmp")
    fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        fh.write("\n".join(lines) + "\n")
    os.replace(str(tmp_path), str(out_path))
    os.chmod(str(out_path), 0o600)
    return {"ok": True, "path": str(out_path), "filename": out_path.name, "count": count}


def _allowed_import_roots() -> List[Path]:
    home = Path.home()
    return [
        (home / "Downloads").resolve(),
        (home / "Documents").resolve(),
        (home / ".local" / "share" / "harbour-tech-web").resolve(),
    ]


def _list_bookmark_import_candidates(roots: Optional[List[Path]] = None) -> List[Dict[str, Any]]:
    scan_dirs = roots if roots is not None else _allowed_import_roots()[:2]
    found: List[Tuple[float, Dict[str, Any]]] = []
    for d in scan_dirs:
        if not d.is_dir():
            continue
        try:
            for entry in os.scandir(str(d)):
                if not entry.is_file():
                    continue
                low = entry.name.lower()
                if not low.endswith((".html", ".htm", ".json")):
                    continue
                st = entry.stat()
                if st.st_size <= 0 or st.st_size > 10 * 1024 * 1024:
                    continue
                found.append((st.st_mtime, {
                    "name": entry.name,
                    "path": str(Path(entry.path).resolve()),
                    "dir": d.name,
                    "size": int(st.st_size),
                }))
        except OSError:
            continue
    found.sort(key=lambda pair: pair[0], reverse=True)
    return [item for _, item in found[:15]]


def _import_bookmarks_from_file(bs_mod: Any, raw_path: str, allowed_roots: Optional[List[Path]] = None) -> Dict[str, Any]:
    if bs_mod is None:
        return {"ok": False, "error": "bookmarks_store_unavailable"}
    p_str = str(raw_path or "").strip()
    if p_str.startswith("file://"):
        p_str = urllib.parse.unquote(p_str[7:])
    if not p_str:
        return {"ok": False, "error": "missing_path"}
    try:
        resolved = Path(p_str).expanduser().resolve()
    except OSError:
        return {"ok": False, "error": "invalid_path"}
    raw_roots = allowed_roots if allowed_roots is not None else _allowed_import_roots()
    roots = [Path(r).expanduser().resolve() for r in raw_roots]
    if not any(resolved == r or r in resolved.parents for r in roots):
        return {"ok": False, "error": "path_outside_allowed_dirs"}
    if not resolved.is_file():
        return {"ok": False, "error": "file_not_found"}
    if resolved.stat().st_size > 10 * 1024 * 1024:
        return {"ok": False, "error": "file_too_large"}

    text = resolved.read_text(encoding="utf-8-sig", errors="replace")
    parsed_items: List[Dict[str, str]] = []
    if resolved.suffix.lower() == ".json":
        try:
            data = json.loads(text)
        except Exception:
            return {"ok": False, "error": "invalid_json"}
        entries = data if isinstance(data, list) else (data.get("bookmarks") if isinstance(data, dict) and isinstance(data.get("bookmarks"), list) else [])
        for entry in entries:
            if isinstance(entry, dict):
                safe_u = _safe_http_url(entry.get("url") or "", 512)
                if safe_u:
                    parsed_items.append({
                        "title": _clean_single(entry.get("title") or safe_u, 120),
                        "url": safe_u,
                        "folder": _clean_single(entry.get("folder") or "", 48),
                    })
    else:
        parser = _NetscapeBookmarkParser()
        parser.feed(text)
        parsed_items = parser.items

    existing_tree = bs_mod.get_bookmarks_tree()
    existing_urls = {
        str(b.get("url") or "").strip().lower()
        for b in (existing_tree.get("bookmarks") or [])
    }
    imported = 0
    created_folders: Set[str] = set()
    for item in parsed_items:
        u = item["url"].strip()
        if not u or u.lower() in existing_urls:
            continue
        existing_urls.add(u.lower())
        fld = item.get("folder", "").strip()
        if fld and fld not in created_folders:
            bs_mod.create_folder(fld)
            created_folders.add(fld)
        res = bs_mod.add_bookmark(item.get("title") or u, u, folder=fld)
        if res.get("ok"):
            imported += 1

    latest_tree = bs_mod.get_bookmarks_tree()
    return {"ok": True, "imported": imported, "filename": resolved.name, **latest_tree}


def _open_techapps_settings_window() -> Dict[str, Any]:
    env = _sailfish_session_env()
    try:
        if shutil.which("dbus-send"):
            res = subprocess.run(
                [
                    "dbus-send",
                    "--session",
                    "--type=method_call",
                    "--dest=com.jolla.settings",
                    "/com/jolla/settings/ui",
                    "com.jolla.settings.ui.showPage",
                    "string:system_settings/system/techapps",
                ],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                timeout=3,
                check=False,
            )
            if res.returncode == 0:
                return {"ok": True, "transport": "dbus"}
        if shutil.which("jolla-settings"):
            subprocess.Popen(
                ["jolla-settings"],
                env=env,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return {"ok": True, "transport": "jolla-settings"}
        return {"ok": False, "error": "settings_unavailable"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def _schedule_profile_relaunch(profile_slug: str) -> None:
    """Spawn a detached delayed relaunch of techweb-launch.sh for the newly selected profile."""
    safe_prof = "child" if profile_slug == "child" else "default"
    data_dir = Path.home() / ".local" / "share" / "harbour-tech-web"
    candidates = [
        data_dir / "runtime" / "engine" / "techweb-launch.sh",
        Path(__file__).resolve().parent / "techweb-launch.sh",
        Path("/usr/share/harbour-tech-web/engine/techweb-launch.sh"),
    ]
    launcher = next((p for p in candidates if p.is_file()), None)
    if launcher is None:
        return
    env = _sailfish_session_env()
    try:
        subprocess.Popen(
            ["/bin/sh", "-c", 'sleep 1.0; exec sh "$1" --profile "$2"', "_", str(launcher), safe_prof],
            env=env,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
    except Exception:
        pass


def _load_maliit_im(ctrl: ControlState, power: RendererPowerManager):
    try:
        mod_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "techweb-maliit-im.py")
        if not os.path.isfile(mod_path):
            return None
        spec = importlib.util.spec_from_file_location("techweb_maliit_im", mod_path)
        if not spec or not spec.loader:
            return None
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)

        bridge_ref: List[Any] = [None]

        def _on_text(bs: int, txt: str) -> None:
            b = bridge_ref[0]
            if b is not None and b.active_target == "web":
                power.wake_renderers()
                ctrl.push_command({"action": "text", "backspaces": bs, "text": txt, "enter": False})
            else:
                ctrl.push_im_event({"op": "text", "backspaces": bs, "text": txt})

        def _on_key(key: str) -> None:
            b = bridge_ref[0]
            if b is not None and b.active_target == "web":
                power.wake_renderers()
                if key == "Enter":
                    b.hide()
                    ctrl.push_command({"action": "key", "key": "Enter", "blurAfter": True})
                    ctrl.update_focus({"focused": False, "placeholder": "", "isPassword": False})
                    ctrl.push_im_event({"op": "hide"})
                else:
                    ctrl.push_command({"action": "key", "key": key, "blurAfter": False})
            else:
                ctrl.push_im_event({"op": "key", "key": key})

        def _on_area(x: int, y: int, w: int, h: int) -> None:
            ctrl.update_im_area(x, y, w, h)

        def _on_hide() -> None:
            ctrl.update_im_area(0, 0, 0, 0)
            ctrl.update_focus({"focused": False, "placeholder": "", "isPassword": False})
            ctrl.push_im_event({"op": "hide"})

        inst = mod.SailfishMaliitBridge(
            on_text=_on_text,
            on_key=_on_key,
            on_area=_on_area,
            on_hide=_on_hide,
        )
        bridge_ref[0] = inst
        ctrl.set_im_available(inst.available)
        return inst
    except Exception:
        return None


# === Loopback HTTP API Handler & Server Entrypoint ===
# Serves authenticated GET/POST endpoints on 127.0.0.1 with strict Host/Origin validation,
# zero wildcard CORS, and separated QML vs Extension 256-bit session tokens.
_EXT_ALLOWED_GET_PATHS = frozenset({
    "/ext/poll",
    "/sensors/location",
    "/sensors/motion",
    "/sensors/status",
})

_EXT_ALLOWED_POST_PATHS = frozenset({
    "/ext/state",
    "/ext/focus",
    "/ext/calendar",
    "/ext/longpress",
    "/ext/visit",
    "/ext/bypass",
    "/calendar/draft",
})


def make_handler(
    ctrl: ControlState,
    power: RendererPowerManager,
    sensors: Any = None,
    parental: Any = None,
    maliit: Any = None,
    qml_token: Optional[str] = None,
    ext_token: Optional[str] = None,
    expected_port: Optional[int] = None,
):
    auth_enabled = bool(qml_token or ext_token)

    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, fmt: str, *args: Any) -> None:
            return

        def _send_json(self, obj: Dict[str, Any], code: int = 200) -> None:
            raw = json.dumps(obj, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(raw)))
            self.send_header("Cache-Control", "no-store")
            self.send_header("X-Content-Type-Options", "nosniff")
            origin = str(self.headers.get("Origin") or "").strip()
            if origin.startswith("chrome-extension://") and _EXT_ORIGIN_RE.fullmatch(origin):
                self.send_header("Access-Control-Allow-Origin", origin)
                self.send_header("Vary", "Origin")
            self.end_headers()
            try:
                self.wfile.write(raw)
            except (BrokenPipeError, ConnectionResetError, OSError):
                pass

        def send_error(self, code: int, message: Optional[str] = None, explain: Optional[str] = None) -> None:
            # Always emit JSON with charset=utf-8 and nosniff on HTTP error paths (SEC-007)
            self._send_json({"ok": False, "error": str(message or "http_error"), "status": int(code)}, int(code))

        def _authorize(self, method: str, path: str) -> bool:
            # 1. Host header check prevents DNS rebinding attacks (require Host when expected_port is set)
            host = str(self.headers.get("Host") or "").strip().lower()
            if expected_port:
                allowed_hosts = (f"127.0.0.1:{expected_port}", f"localhost:{expected_port}")
                if not host or host not in allowed_hosts:
                    self._send_json({"ok": False, "error": "forbidden_host"}, 403)
                    return False
            elif host:
                if not (host.startswith("127.0.0.1") or host.startswith("localhost")):
                    self._send_json({"ok": False, "error": "forbidden_host"}, 403)
                    return False

            # 2. Origin header check blocks cross-origin web pages (strict chrome-extension://<id> only)
            origin = str(self.headers.get("Origin") or "").strip()
            if origin and not (origin.startswith("chrome-extension://") and _EXT_ORIGIN_RE.fullmatch(origin)):
                self._send_json({"ok": False, "error": "forbidden_origin"}, 403)
                return False

            if not auth_enabled:
                return True

            supplied = str(self.headers.get("X-TechWeb-Token") or "").strip()
            if not supplied:
                self._send_json({"ok": False, "error": "missing_token"}, 403)
                return False

            if qml_token and hmac.compare_digest(supplied, qml_token):
                return True

            if ext_token and hmac.compare_digest(supplied, ext_token):
                allowed = _EXT_ALLOWED_GET_PATHS if method == "GET" else _EXT_ALLOWED_POST_PATHS
                if path in allowed:
                    return True
                self._send_json({"ok": False, "error": "insufficient_scope"}, 403)
                return False

            self._send_json({"ok": False, "error": "invalid_token"}, 403)
            return False

        def _read_json(self) -> Optional[Dict[str, Any]]:
            raw_len = str(self.headers.get("Content-Length") or "0").strip()
            try:
                n = int(raw_len)
            except ValueError:
                self._send_json({"ok": False, "error": "invalid_content_length"}, 400)
                return None
            if n < 0 or n > 65536:
                self._send_json({"ok": False, "error": "payload_too_large"}, 413)
                return None
            if n == 0:
                return {}
            raw = self.rfile.read(n)
            try:
                decoded = raw.decode("utf-8")
            except UnicodeDecodeError:
                self._send_json({"ok": False, "error": "invalid_utf8"}, 400)
                return None
            try:
                obj = json.loads(decoded)
                return obj if isinstance(obj, dict) else {}
            except Exception:
                self._send_json({"ok": False, "error": "invalid_json"}, 400)
                return None

        def do_OPTIONS(self) -> None:
            origin = str(self.headers.get("Origin") or "").strip()
            host = str(self.headers.get("Host") or "").strip().lower()
            host_ok = (
                bool(host) and host in (f"127.0.0.1:{expected_port}", f"localhost:{expected_port}")
                if expected_port
                else ((not host) or host.startswith("127.0.0.1") or host.startswith("localhost"))
            )
            if host_ok and origin.startswith("chrome-extension://") and _EXT_ORIGIN_RE.fullmatch(origin):
                self.send_response(204)
                self.send_header("Access-Control-Allow-Origin", origin)
                self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
                self.send_header("Access-Control-Allow-Headers", "Content-Type, X-TechWeb-Token")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.send_header("Vary", "Origin")
                self.end_headers()
                return
            self._send_json({"ok": False, "error": "cors_disabled"}, 403)

        def do_GET(self) -> None:
            parsed = urllib.parse.urlparse(self.path)
            path = parsed.path
            if not self._authorize("GET", path):
                return
            if path == "/ui/events":
                qs = urllib.parse.parse_qs(parsed.query)
                try:
                    since = int((qs.get("since") or ["0"])[0])
                except Exception:
                    since = 0
                self._send_json(ctrl.wait_ui_snapshot(since, timeout=25.0))
            elif path == "/state":
                self._send_json(ctrl.get_state())
            elif path == "/focus":
                self._send_json(ctrl.get_focus())
            elif path == "/otp":
                otp = read_validated_otp()
                if otp:
                    self._send_json({"ok": True, "hasOtp": True, **otp})
                else:
                    self._send_json({"ok": True, "hasOtp": False, "code": "", "sender": ""})
            elif path == "/ext/poll":
                cmds = ctrl.poll_commands(timeout=15.0)
                self._send_json({"ok": True, "commands": cmds})
            elif path == "/history":
                is_child_prof = parental is not None and parental.get_active_chromium_profile() == "child"
                prof_slug = "child" if is_child_prof else "default"
                disk_items = _read_chromium_history_entries(prof_slug, limit=80)
                merged = _merge_history_entries(ctrl.get_recent_history(), disk_items, limit=80)
                self._send_json({"ok": True, "readOnly": is_child_prof, "items": merged})
            elif path == "/data/import-candidates":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                self._send_json({"ok": True, "files": _list_bookmark_import_candidates()})
            elif path == "/bookmarks":
                bs = _load_bookmarks_store()
                is_child_prof = parental is not None and parental.get_active_chromium_profile() == "child"
                if bs is not None:
                    if is_child_prof:
                        self._send_json(bs.get_bookmarks_tree(child_bookmarks=parental.ensure_child_bookmarks()))
                    else:
                        self._send_json(bs.get_bookmarks_tree())
                else:
                    bms = []
                    if is_child_prof:
                        bms = parental.ensure_child_bookmarks()
                    else:
                        bm_path = os.path.expanduser("~/.local/share/harbour-tech-web/bookmarks.json")
                        if os.path.isfile(bm_path):
                            try:
                                with open(bm_path, "r", encoding="utf-8") as f:
                                    bms = json.load(f)
                            except Exception:
                                bms = []
                    self._send_json({"ok": True, "readOnly": is_child_prof, "folders": [], "bookmarks": bms, "rootBookmarks": bms, "folderBookmarks": {}})
            elif path == "/im/status":
                if maliit is not None:
                    st = maliit.get_status()
                    st["ok"] = True
                    self._send_json(st)
                else:
                    self._send_json({"ok": True, "available": False, "visible": False, "height": 0})
            elif path == "/search-engine":
                se = _load_search_engines()
                if se is not None:
                    self._send_json(se.get_configured_search_engine())
                else:
                    self._send_json({"ok": True, "engineId": "google", "name": "Google", "homeUrl": "https://www.google.com"})
            elif path == "/parental/status":
                if parental is not None:
                    self._send_json(parental.get_status())
                else:
                    self._send_json({"ok": True, "isChild": False, "pinConfigured": False})
            elif path == "/sensors/status":
                if sensors is not None:
                    self._send_json(sensors.get_status())
                else:
                    self._send_json({"ok": False, "error": "Sensor bridge unavailable"})
            elif path == "/sensors/location":
                if sensors is None:
                    self._send_json({"ok": False, "code": 2, "message": "Sensor bridge unavailable"})
                else:
                    qs = urllib.parse.parse_qs(parsed.query)
                    hi = str((qs.get("highAccuracy") or ["0"])[0]).lower() in ("1", "true", "yes")
                    try:
                        mw = float((qs.get("maxWait") or ["3.0"])[0])
                    except Exception:
                        mw = 3.0
                    self._send_json(sensors.get_location(high_accuracy=hi, max_wait=mw))
            elif path == "/sensors/motion":
                if sensors is None:
                    self._send_json({"ok": False, "allowed": False})
                else:
                    self._send_json(sensors.get_motion_snapshot())
            else:
                self._send_json({"ok": False, "error": "Not found"}, 404)

        def _check_nav_url_allowed(self, raw_url: str) -> Tuple[bool, str]:
            """Canonicalize and validate navigation URL across /navigate, /open-app, and /newtab (SEC-002/SEC-003)."""
            raw_s = str(raw_url or "").strip()
            ug = _load_url_guard()
            is_dangerous = ug.is_dangerous_or_internal_url(raw_s, allow_about_blank=True) if ug is not None else False
            if parental is not None:
                pst = parental.get_status()
                if pst.get("isChild") and pst.get("blockInternalPages") and (is_dangerous or parental.is_internal_bypass_url(raw_s)):
                    parental.record_bypass_attempt("internal_page", details=raw_s[:300])
                    parental.record_visit(raw_s[:300], title="Blocked internal page", status="blocked", reason="internal_url_blocked")
                    self._send_json({"ok": False, "blocked": True, "reason": "internal_url_blocked"})
                    return (False, "")
            # Even in Adult mode, block dangerous non-HTTP(S) schemes (file://, javascript:, data:, chrome-extension://)
            # that could read /techweb-ext/config.json or execute script in tab context.
            if raw_s and is_dangerous:
                self._send_json({"ok": False, "blocked": True, "reason": "disallowed_url_scheme"}, 400)
                return (False, "")
            nav_url = _normalize_url(raw_s)
            if parental is not None:
                pst = parental.get_status()
                if pst.get("isChild") and pst.get("blockInternalPages") and parental.is_internal_bypass_url(nav_url):
                    parental.record_bypass_attempt("internal_page", details=nav_url)
                    parental.record_visit(nav_url, title="Blocked internal page", status="blocked", reason="internal_url_blocked")
                    self._send_json({"ok": False, "blocked": True, "reason": "internal_url_blocked"})
                    return (False, "")
            return (True, nav_url)

        def do_POST(self) -> None:
            path = urllib.parse.urlparse(self.path).path
            if not self._authorize("POST", path):
                return
            body = self._read_json()
            if body is None:
                return
            if path == "/ext/state":
                ctrl.update_state(body)
                self._send_json({"ok": True})
            elif path == "/ext/focus":
                ctrl.update_focus(body)
                self._send_json({"ok": True})
            elif path == "/ext/calendar":
                ctrl.update_calendar_event(body)
                self._send_json({"ok": True})
            elif path == "/ext/longpress":
                ctrl.push_longpress(body)
                self._send_json({"ok": True})
            elif path == "/ext/visit":
                if parental is not None:
                    res = parental.record_visit(
                        str(body.get("url") or ""),
                        title=str(body.get("title") or ""),
                        status=str(body.get("status") or "allowed"),
                        reason=str(body.get("reason") or ""),
                    )
                    self._send_json(res)
                else:
                    self._send_json({"ok": True, "logged": False})
            elif path == "/ext/bypass":
                if parental is not None:
                    res = parental.record_bypass_attempt(
                        str(body.get("context") or "bypass"),
                        details=str(body.get("details") or ""),
                    )
                    self._send_json(res)
                else:
                    self._send_json({"ok": True, "recorded": False})
            elif path == "/parental/verify-pin":
                if parental is None:
                    self._send_json({"ok": False, "error": "parental_unavailable"}, 503)
                else:
                    res = parental.verify_pin(
                        str(body.get("pin") or ""),
                        context=str(body.get("context") or "compositor_pin"),
                    )
                    self._send_json(res)
            elif path == "/parental/switch":
                if parental is None:
                    self._send_json({"ok": False, "error": "parental_unavailable"}, 503)
                else:
                    target = str(body.get("target") or "adult")
                    pin = str(body.get("pin") or "")
                    ctx = str(body.get("context") or ("compositor_switch_to_adult" if target == "adult" else "compositor_switch_to_child"))
                    res = parental.switch_profile(target, pin=pin, context=ctx, terminate_old_session=False)
                    if res.get("ok"):
                        res["restartRequired"] = True
                        if body.get("relaunch", True):
                            _schedule_profile_relaunch(str(res.get("chromiumProfile") or "default"))
                    self._send_json(res)
            elif path == "/open-techapps":
                self._send_json(_open_techapps_settings_window())
            elif path == "/calendar/send-detected":
                raw_ev = ctrl.pop_calendar_event()
                if not raw_ev:
                    self._send_json({"ok": False, "error": "no_detected_event"})
                else:
                    draft = build_web_calendar_draft(raw_ev)
                    self._send_json(dispatch_to_tech_calendar(draft))
            elif path == "/calendar/dismiss":
                ctrl.pop_calendar_event()
                self._send_json({"ok": True})
            elif path == "/calendar/send-page":
                power.wake_renderers()
                ctrl.push_command({"action": "capture_calendar"})
                self._send_json({"ok": True, "queued": True})
            elif path == "/calendar/draft":
                draft = build_web_calendar_draft(body if isinstance(body, dict) else {})
                self._send_json(dispatch_to_tech_calendar(draft))
            elif path == "/navigate":
                power.wake_renderers()
                allowed, nav_url = self._check_nav_url_allowed(str(body.get("url") or ""))
                if not allowed:
                    return
                ctrl.push_command({"action": "navigate", "url": nav_url})
                self._send_json({"ok": True})
            elif path == "/open-app":
                power.wake_renderers()
                allowed, nav_url = self._check_nav_url_allowed(str(body.get("url") or ""))
                if not allowed:
                    return
                ctrl.push_command({"action": "openapp", "url": nav_url})
                self._send_json({"ok": True})
            elif path == "/back":
                power.wake_renderers()
                ctrl.push_command({"action": "back"})
                self._send_json({"ok": True})
            elif path == "/forward":
                power.wake_renderers()
                ctrl.push_command({"action": "forward"})
                self._send_json({"ok": True})
            elif path == "/reload":
                power.wake_renderers()
                ctrl.push_command({"action": "reload"})
                self._send_json({"ok": True})
            elif path == "/im/show":
                if maliit is None:
                    self._send_json({"ok": False, "available": False})
                else:
                    res = maliit.show(
                        target=str(body.get("target") or "qml"),
                        mode=str(body.get("mode") or "text"),
                        surrounding_text=str(body.get("text") or ""),
                    )
                    ctrl.set_im_available(maliit.available)
                    self._send_json(res)
            elif path == "/im/hide":
                if maliit is not None:
                    res = maliit.hide()
                    ctrl.update_im_area(0, 0, 0, 0)
                    self._send_json(res)
                else:
                    ctrl.update_im_area(0, 0, 0, 0)
                    self._send_json({"ok": True, "available": False})
            elif path == "/text":
                power.wake_renderers()
                ctrl.push_command({
                    "action": "text",
                    "backspaces": int(body.get("backspaces") or 0),
                    "text": str(body.get("text") or ""),
                    "enter": bool(body.get("enter")),
                })
                self._send_json({"ok": True})
            elif path == "/key":
                power.wake_renderers()
                blur_after = bool(body.get("blurAfter"))
                ctrl.push_command({
                    "action": "key",
                    "key": str(body.get("key") or "Enter"),
                    "blurAfter": blur_after,
                })
                if blur_after:
                    ctrl.update_focus({"focused": False, "placeholder": "", "isPassword": False})
                self._send_json({"ok": True})
            elif path == "/blur":
                ctrl.push_command({"action": "blur"})
                ctrl.update_focus({"focused": False, "placeholder": "", "isPassword": False})
                self._send_json({"ok": True})
            elif path == "/raise":
                power.wake_renderers()
                seq = ctrl.bump_raise()
                self._send_json({"ok": True, "raiseSeq": seq})
            elif path == "/power/sleep":
                self._send_json(power.sleep_renderers())
            elif path == "/power/wake":
                self._send_json(power.wake_renderers())
            elif path == "/viewport-mode":
                mode = "desktop" if str(body.get("mode") or "").strip().lower() == "desktop" else "mobile"
                data_dir = Path.home() / ".local" / "share" / "harbour-tech-web"
                s_path = data_dir / "settings.json"
                try:
                    cur_s = json.loads(s_path.read_text(encoding="utf-8")) if s_path.is_file() else {}
                    if not isinstance(cur_s, dict):
                        cur_s = {}
                    cur_s["defaultUa"] = mode
                    s_path.parent.mkdir(parents=True, exist_ok=True)
                    tmp_s = s_path.with_suffix(".json.tmp")
                    tmp_s.write_text(json.dumps(cur_s, ensure_ascii=False, indent=2), encoding="utf-8")
                    os.replace(str(tmp_s), str(s_path))
                except Exception:
                    pass
                power.wake_renderers()
                ctrl.push_command({"action": "viewport_mode", "mode": mode, "reload": bool(body.get("reload", True))})
                self._send_json({"ok": True, "mode": mode})
            elif path == "/update/channel":
                if parental is not None and parental.get_status().get("isChild"):
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                ch = str(body.get("channel") or "stable")
                self._send_json(ctrl.set_update_channel(ch))
            elif path == "/history/clear":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                ctrl.clear_recent_history()
                db_cleared = _clear_chromium_history("default")
                self._send_json({"ok": True, "dbCleared": db_cleared})
            elif path == "/data/export-bookmarks":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                if bs is None:
                    self._send_json({"ok": False, "error": "bookmarks_store_unavailable"}, 503)
                    return
                self._send_json(_export_bookmarks_netscape_html(bs))
            elif path == "/data/import-bookmarks":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                self._send_json(_import_bookmarks_from_file(bs, str(body.get("path") or "")))
            elif path in ("/open-settings", "/open-updates"):
                if parental is not None and parental.get_status().get("isChild"):
                    if path == "/open-updates":
                        self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                        return
                    # In Child mode, open unified TechApps settings (PIN-locked) unless guardian PIN supplied
                    pin = str(body.get("pin") or "")
                    if pin:
                        ver = parental.verify_pin(pin, context="compositor_open_settings")
                        if not ver.get("ok"):
                            self._send_json(ver, 403)
                            return
                    else:
                        self._send_json(_open_techapps_settings_window())
                        return
                try:
                    env = _sailfish_session_env()
                    requested_page = "updates" if path == "/open-updates" else str(body.get("page") or "").strip().lower()
                    if requested_page in ("updates", "vault", "import_export"):
                        env["TECHWEB_START_PAGE"] = requested_page
                        try:
                            flag_path = Path.home() / ".local" / "share" / "harbour-tech-web" / ".start_page"
                            flag_path.parent.mkdir(parents=True, exist_ok=True)
                            flag_path.write_text(requested_page + "\n", encoding="utf-8")
                        except OSError:
                            pass
                    subprocess.Popen(
                        ["sailfish-qml", "harbour-tech-web"],
                        env=env,
                        stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL,
                        start_new_session=True,
                    )
                    self._send_json({"ok": True})
                except Exception as exc:
                    self._send_json({"ok": False, "error": str(exc)}, 500)
            elif path == "/otp/consume":
                otp = read_validated_otp()
                _unlink_otp_safely()
                ctrl.clear_otp_cache()
                if otp and _OTP_STRICT_RE.fullmatch(otp["code"]):
                    ctrl.push_command({"action": "otp", "code": otp["code"]})
                    self._send_json({"ok": True, "code": otp["code"]})
                else:
                    self._send_json({"ok": False, "error": "no_valid_otp"})
            elif path == "/otp/dismiss":
                _unlink_otp_safely()
                ctrl.clear_otp_cache()
                self._send_json({"ok": True})
            elif path == "/bookmarks/add":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                if bs is None:
                    self._send_json({"ok": False, "error": "bookmarks_store_unavailable"}, 503)
                    return
                res = bs.add_bookmark(
                    str(body.get("title") or ""),
                    str(body.get("url") or ""),
                    folder=str(body.get("folder") or ""),
                )
                self._send_json(res)
            elif path == "/bookmarks/delete":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                if bs is None:
                    self._send_json({"ok": False, "error": "bookmarks_store_unavailable"}, 503)
                    return
                self._send_json(bs.delete_bookmark(str(body.get("id") or "")))
            elif path == "/bookmarks/move":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                if bs is None:
                    self._send_json({"ok": False, "error": "bookmarks_store_unavailable"}, 503)
                    return
                self._send_json(bs.move_bookmark(str(body.get("id") or ""), folder=str(body.get("folder") or "")))
            elif path == "/bookmarks/folder/create":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                if bs is None:
                    self._send_json({"ok": False, "error": "bookmarks_store_unavailable"}, 503)
                    return
                self._send_json(bs.create_folder(str(body.get("name") or "")))
            elif path == "/bookmarks/folder/delete":
                if parental is not None and parental.get_active_chromium_profile() == "child":
                    self._send_json({"ok": False, "error": "child_mode_restricted"}, 403)
                    return
                bs = _load_bookmarks_store()
                if bs is None:
                    self._send_json({"ok": False, "error": "bookmarks_store_unavailable"}, 503)
                    return
                key = str(body.get("id") or body.get("name") or "")
                self._send_json(bs.delete_folder(key))
            elif path == "/newtab":
                raw_new_url = str(body.get("url") or "").strip()
                allowed, nav_url = self._check_nav_url_allowed(raw_new_url)
                if not allowed:
                    return
                ctrl.push_command({"action": "newtab", "url": nav_url})
                self._send_json({"ok": True})
            elif path == "/switchtab":
                ctrl.push_command({"action": "switchtab", "id": str(body.get("id") or "")})
                self._send_json({"ok": True})
            elif path == "/closetab":
                ctrl.push_command({"action": "closetab", "id": str(body.get("id") or "")})
                self._send_json({"ok": True})
            else:
                self._send_json({"ok": False, "error": "Not found"}, 404)

    return Handler


class _ReusableThreadingHTTPServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True


def main() -> None:
    if len(sys.argv) < 2:
        sys.exit("Usage: techweb-control-bridge.py <bridge_port> [initial_url] [initial_title]")
    bridge_port = int(sys.argv[1])
    init_url = sys.argv[2] if len(sys.argv) > 2 else ""
    init_title = sys.argv[3] if len(sys.argv) > 3 else "Tech-Web"
    ctrl = ControlState(init_url, init_title)
    power = RendererPowerManager()
    power.wake_renderers(force_scan=True)
    sensors = _load_sailfish_sensors()
    parental = _load_parental_core()
    maliit = _load_maliit_im(ctrl, power)
    atexit.register(power.wake_renderers)
    if sensors is not None:
        atexit.register(sensors.close)
    if maliit is not None:
        atexit.register(maliit.close)

    def _on_sig(_signum, _frame):
        try:
            power.wake_renderers()
            if maliit is not None:
                maliit.close()
            if sensors is not None:
                sensors.close()
        finally:
            os._exit(0)

    signal.signal(signal.SIGTERM, _on_sig)
    signal.signal(signal.SIGINT, _on_sig)

    qml_token = (os.environ.get("TECHWEB_QML_TOKEN") or "").strip() or secrets.token_urlsafe(32)
    ext_token = (os.environ.get("TECHWEB_EXT_TOKEN") or "").strip() or secrets.token_urlsafe(32)
    info_file = (os.environ.get("TECHWEB_BRIDGE_INFO_FILE") or "").strip()

    srv = _ReusableThreadingHTTPServer(("127.0.0.1", bridge_port), make_handler(ctrl, power, sensors, parental, maliit))
    actual_port = int(srv.server_port)
    srv.RequestHandlerClass = make_handler(
        ctrl,
        power,
        sensors,
        parental,
        maliit,
        qml_token=qml_token,
        ext_token=ext_token,
        expected_port=actual_port,
    )

    if info_file:
        try:
            info_path = Path(info_file)
            info_path.parent.mkdir(parents=True, exist_ok=True)
            tmp_path = info_path.with_suffix(".json.tmp")
            fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(
                    {
                        "port": actual_port,
                        "pid": os.getpid(),
                        "qmlToken": qml_token,
                        "extToken": ext_token,
                    },
                    fh,
                    separators=(",", ":"),
                )
            os.replace(str(tmp_path), str(info_path))
            os.chmod(str(info_path), 0o600)
        except OSError:
            pass

    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        power.wake_renderers()
        if sensors is not None:
            sensors.close()


if __name__ == "__main__":
    main()
