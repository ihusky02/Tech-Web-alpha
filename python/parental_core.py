#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
# Shared Parental Control engine providing Adult/Child profile isolation, PBKDF2-hashed
# 6-digit Guardian PINs with exponential lockout, HMAC-sealed policy storage, and hash-chained SQLite audits.
"""parental_core.py - Shared Parental Control, Profile Isolation, 6-Digit PIN & Audit Log engine.

Used across:
  - python/techweb_backend.py (Tech-Web Silica Hub & first-run onboarding)
  - techapps-settings/plugin/techweb_settings_helper.py (Sailfish Settings -> TechApps -> Tech-Web)
  - engine/techweb-control-bridge.py (Live Chromium runtime visit logging & bypass detection)

Security properties:
  - 6-digit guardian PIN is NEVER stored or logged in plaintext; stored via PBKDF2-HMAC-SHA256
    (600,000 iterations, 16-byte random salt) and verified in constant time.
  - Persistent exponential lockout on repeated wrong PIN attempts (survives app restarts).
  - One-time 8-character recovery code generated on PIN creation/reset (also PBKDF2-hashed).
  - Tamper-evident SQLite audit log (WAL mode, 0600 permissions) with SHA-256 hash chaining
    plus HMAC-SHA256 integrity seal on parental_policy.json.
  - Strictly logs browsing visits ONLY when activeProfile == 'child' (zero logging in adult mode).
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import re
import secrets
import signal
import sqlite3
import threading
import time
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

try:
    import url_guard as _url_guard
except Exception:
    _url_guard = None

# === Constants, Lockout Schedule & Child Default Bookmarks ===
# Configures PBKDF2 parameters, lockout thresholds, blocked internal URLs, and locale-aware child bookmarks.
APP_NAME = "harbour-tech-web"
PIN_RE = re.compile(r"^[0-9]{6}$")
RECOVERY_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789"
PBKDF2_ITERATIONS = 600_000
PBKDF2_MIN_ITERATIONS = 100_000

# Lockout schedule: (consecutive_failures_threshold, lockout_seconds)
LOCKOUT_SCHEDULE: Tuple[Tuple[int, int], ...] = (
    (10, 1800),  # 30 minutes
    (7, 600),    # 10 minutes
    (5, 120),    # 2 minutes
    (3, 30),     # 30 seconds
)

CHILD_WIKI_BY_LANG: Dict[str, Tuple[str, str]] = {
    "pl": ("https://pl.m.wikipedia.org", "Nauka"),
    "de": ("https://de.m.wikipedia.org", "Wissen"),
    "fr": ("https://fr.m.wikipedia.org", "Savoir"),
    "es": ("https://es.m.wikipedia.org", "Aprender"),
    "en": ("https://en.m.wikipedia.org", "Learning"),
}


def get_system_language() -> str:
    """Detect active 2-letter Sailfish OS system language from env or locale.conf."""
    for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
        val = (os.environ.get(var) or "").strip()
        if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
            first = val.split(":")[0].strip()
            code = re.split(r"[_.\-@]", first)[0].lower()
            if len(code) == 2 and code.isalpha():
                return code
    for p in (Path.home() / ".config" / "locale.conf", Path("/etc/locale.conf")):
        try:
            if p.is_file():
                for line in p.read_text(encoding="utf-8", errors="ignore").splitlines():
                    line = line.strip()
                    if line.startswith(("LC_ALL=", "LC_MESSAGES=", "LANG=")):
                        raw = line.split("=", 1)[1].strip().strip('"').strip("'")
                        if raw and raw.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
                            code = re.split(r"[_.\-@]", raw)[0].lower()
                            if len(code) == 2 and code.isalpha():
                                return code
        except OSError:
            pass
    return "en"


def _default_child_bookmarks(lang: Optional[str] = None) -> List[Dict[str, Any]]:
    code = (lang or get_system_language()).lower()
    wiki_url, folder = CHILD_WIKI_BY_LANG.get(code, CHILD_WIKI_BY_LANG["en"])
    return [
        {
            "id": "cbm_ddg",
            "title": "DuckDuckGo",
            "url": "https://duckduckgo.com",
            "folder": "Search",
            "updatedAt": 1700000000,
        },
        {
            "id": "cbm_wiki",
            "title": "Wikipedia",
            "url": wiki_url,
            "folder": folder,
            "updatedAt": 1700000001,
        },
    ]

BLOCKED_INTERNAL_PREFIXES: Tuple[str, ...] = (
    "chrome://settings",
    "chrome://extensions",
    "chrome://flags",
    "chrome://policy",
    "chrome://inspect",
    "chrome://net-internals",
    "chrome://chrome-urls",
    "chrome-extension://",
    "view-source:",
)

_CORE_LOCK = threading.RLock()


# === Policy Storage & HMAC Integrity Sealing ===
# Loads and atomically writes parental_policy.json with PBKDF2 hashing and HMAC-SHA256 tamper seals.
def _data_dir(base_dir: Optional[Path] = None) -> Path:
    if base_dir is not None:
        return Path(base_dir)
    env_override = os.environ.get("TECHWEB_DATA_DIR")
    if env_override:
        return Path(env_override)
    return Path.home() / ".local" / "share" / APP_NAME


def _policy_path(base_dir: Optional[Path] = None) -> Path:
    return _data_dir(base_dir) / "parental_policy.json"


def _audit_db_path(base_dir: Optional[Path] = None) -> Path:
    return _data_dir(base_dir) / "parental_audit.db"


def _child_bookmarks_path(base_dir: Optional[Path] = None) -> Path:
    return _data_dir(base_dir) / "bookmarks_child.json"


def _default_policy() -> Dict[str, Any]:
    return {
        "v": 1,
        "setupCompleted": False,
        "activeProfile": "adult",
        "pinConfigured": False,
        "pinSalt": "",
        "pinHash": "",
        "pinIter": PBKDF2_ITERATIONS,
        "recoverySalt": "",
        "recoveryHash": "",
        "sealSalt": base64.b64encode(secrets.token_bytes(16)).decode("ascii"),
        "failedAttempts": 0,
        "lockedUntil": 0,
        "lastGuardianReviewAt": 0,
        "lastGuardianReviewEventId": 0,
        "logFullUrl": True,
        "retentionDays": 30,
        "blockInternalPages": True,
        "updatedAt": int(time.time()),
    }


def _pbkdf2_hex(secret_str: str, salt_b64: str, iterations: int = PBKDF2_ITERATIONS) -> str:
    salt = base64.b64decode(salt_b64.encode("ascii"))
    dk = hashlib.pbkdf2_hmac("sha256", secret_str.encode("utf-8"), salt, int(iterations), dklen=32)
    return dk.hex()


def _compute_policy_mac(policy: Dict[str, Any]) -> str:
    """Compute integrity seal over core policy fields so out-of-band edits are flagged."""
    seal_key_material = (
        str(policy.get("sealSalt") or "")
        + "|"
        + str(policy.get("pinSalt") or "")
        + "|techweb-parental-v1"
    ).encode("utf-8")
    key = hashlib.sha256(seal_key_material).digest()
    canonical_fields = {
        "v": int(policy.get("v") or 1),
        "setupCompleted": bool(policy.get("setupCompleted", False)),
        "activeProfile": str(policy.get("activeProfile") or "adult"),
        "pinConfigured": bool(policy.get("pinConfigured", False)),
        "pinSalt": str(policy.get("pinSalt") or ""),
        "pinHash": str(policy.get("pinHash") or ""),
        "pinIter": int(policy.get("pinIter") or PBKDF2_ITERATIONS),
        "recoverySalt": str(policy.get("recoverySalt") or ""),
        "recoveryHash": str(policy.get("recoveryHash") or ""),
        "failedAttempts": int(policy.get("failedAttempts") or 0),
        "lockedUntil": int(policy.get("lockedUntil") or 0),
        "logFullUrl": bool(policy.get("logFullUrl", True)),
        "retentionDays": int(policy.get("retentionDays") or 30),
        "blockInternalPages": bool(policy.get("blockInternalPages", True)),
    }
    blob = json.dumps(canonical_fields, sort_keys=True, separators=(",", ":")).encode("utf-8")
    return hmac.new(key, blob, hashlib.sha256).hexdigest()


def _write_policy(policy: Dict[str, Any], base_dir: Optional[Path] = None) -> None:
    d = _data_dir(base_dir)
    d.mkdir(parents=True, exist_ok=True)
    to_save = dict(policy)
    to_save["updatedAt"] = int(time.time())
    to_save["policyMac"] = _compute_policy_mac(to_save)
    p = _policy_path(base_dir)
    tmp = p.with_suffix(".json.tmp")
    raw = json.dumps(to_save, ensure_ascii=False, indent=2)
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, raw.encode("utf-8"))
        os.fsync(fd)
    finally:
        os.close(fd)
    try:
        os.chmod(str(tmp), 0o600)
    except OSError:
        pass
    os.replace(str(tmp), str(p))


def _load_policy(base_dir: Optional[Path] = None) -> Tuple[Dict[str, Any], bool]:
    """Load policy and return (policy_dict, policy_tampered)."""
    p = _policy_path(base_dir)
    if not p.is_file():
        return _default_policy(), False
    try:
        raw = json.loads(p.read_text(encoding="utf-8"))
        if not isinstance(raw, dict):
            return _default_policy(), True
    except Exception:
        return _default_policy(), True

    pol = _default_policy()
    pol.update(raw)
    if pol.get("activeProfile") not in ("adult", "child"):
        pol["activeProfile"] = "adult"
        return pol, True

    stored_mac = str(raw.get("policyMac") or "")
    expected_mac = _compute_policy_mac(pol)
    tampered = bool(stored_mac) and not hmac.compare_digest(stored_mac, expected_mac)
    if not stored_mac and bool(pol.get("setupCompleted")):
        tampered = True
    return pol, tampered


# === Hash-Chained SQLite Audit Log & Tamper Verification ===
# Manages WAL-mode visits and security_events tables, retention pruning, and full hash-chain verification.
def _open_audit_db(base_dir: Optional[Path] = None) -> sqlite3.Connection:
    d = _data_dir(base_dir)
    d.mkdir(parents=True, exist_ok=True)
    db_path = _audit_db_path(base_dir)
    existed = db_path.is_file()
    conn = sqlite3.connect(str(db_path), timeout=5.0)
    conn.row_factory = sqlite3.Row
    if not existed:
        try:
            os.chmod(str(db_path), 0o600)
        except OSError:
            pass
    conn.execute("PRAGMA journal_mode=WAL")
    conn.execute("PRAGMA synchronous=NORMAL")
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS visits (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts INTEGER NOT NULL,
            profile TEXT NOT NULL,
            domain TEXT NOT NULL,
            url TEXT NOT NULL,
            title TEXT NOT NULL,
            status TEXT NOT NULL,
            reason TEXT NOT NULL,
            prev_hash TEXT NOT NULL,
            row_hash TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_visits_ts ON visits(ts DESC);
        CREATE INDEX IF NOT EXISTS idx_visits_domain ON visits(domain);

        CREATE TABLE IF NOT EXISTS security_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            ts INTEGER NOT NULL,
            event_type TEXT NOT NULL,
            context TEXT NOT NULL,
            details TEXT NOT NULL,
            attempt_num INTEGER NOT NULL DEFAULT 0,
            prev_hash TEXT NOT NULL,
            row_hash TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_sec_ts ON security_events(ts DESC);
        CREATE INDEX IF NOT EXISTS idx_sec_type ON security_events(event_type);

        CREATE TABLE IF NOT EXISTS audit_meta (
            k TEXT PRIMARY KEY,
            v TEXT NOT NULL
        );
        """
    )
    return conn


def _hash_visit_row(ts: int, profile: str, domain: str, url: str, title: str, status: str, reason: str, prev_hash: str) -> str:
    payload = f"V|{ts}|{profile}|{domain}|{url}|{title}|{status}|{reason}|{prev_hash}".encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def _hash_sec_row(ts: int, event_type: str, context: str, details: str, attempt_num: int, prev_hash: str) -> str:
    payload = f"S|{ts}|{event_type}|{context}|{details}|{attempt_num}|{prev_hash}".encode("utf-8")
    return hashlib.sha256(payload).hexdigest()


def _meta_get(conn: sqlite3.Connection, key: str, default: str = "") -> str:
    row = conn.execute("SELECT v FROM audit_meta WHERE k = ?", (key,)).fetchone()
    return str(row["v"]) if row else default


def _meta_set(conn: sqlite3.Connection, key: str, val: str) -> None:
    conn.execute("INSERT OR REPLACE INTO audit_meta (k, v) VALUES (?, ?)", (key, str(val)))


def _append_security_event_conn(
    conn: sqlite3.Connection,
    event_type: str,
    context: str,
    details: str = "",
    attempt_num: int = 0,
    ts: Optional[int] = None,
) -> int:
    now = int(time.time()) if ts is None else int(ts)
    prev_hash = _meta_get(conn, "last_sec_hash", "GENESIS")
    row_hash = _hash_sec_row(now, event_type, context, details, int(attempt_num), prev_hash)
    cur = conn.execute(
        """
        INSERT INTO security_events (ts, event_type, context, details, attempt_num, prev_hash, row_hash)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """,
        (now, event_type, context[:120], details[:400], int(attempt_num), prev_hash, row_hash),
    )
    _meta_set(conn, "last_sec_hash", row_hash)
    _meta_set(conn, "last_sec_id", str(cur.lastrowid))
    return int(cur.lastrowid or 0)


def _prune_old_records(conn: sqlite3.Connection, retention_days: int) -> None:
    days = max(1, min(365, int(retention_days or 30)))
    cutoff = int(time.time()) - days * 86400
    old_v = conn.execute("SELECT COUNT(*) AS c FROM visits WHERE ts < ?", (cutoff,)).fetchone()["c"]
    if old_v > 0:
        conn.execute("DELETE FROM visits WHERE ts < ?", (cutoff,))
        first = conn.execute("SELECT prev_hash FROM visits ORDER BY id ASC LIMIT 1").fetchone()
        _meta_set(conn, "visit_anchor_hash", str(first["prev_hash"]) if first else _meta_get(conn, "last_visit_hash", "GENESIS"))
    old_s = conn.execute("SELECT COUNT(*) AS c FROM security_events WHERE ts < ?", (cutoff,)).fetchone()["c"]
    if old_s > 0:
        conn.execute("DELETE FROM security_events WHERE ts < ?", (cutoff,))
        first_s = conn.execute("SELECT prev_hash FROM security_events ORDER BY id ASC LIMIT 1").fetchone()
        _meta_set(conn, "sec_anchor_hash", str(first_s["prev_hash"]) if first_s else _meta_get(conn, "last_sec_hash", "GENESIS"))


def verify_audit_integrity(base_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Verify policy MAC and SQLite SHA-256 hash chains for tamper detection."""
    with _CORE_LOCK:
        _pol, policy_tampered = _load_policy(base_dir)
        visits_tampered = False
        sec_tampered = False
        db_path = _audit_db_path(base_dir)
        if db_path.is_file():
            try:
                conn = _open_audit_db(base_dir)
                try:
                    # Verify visits chain
                    anchor_v = _meta_get(conn, "visit_anchor_hash", "GENESIS")
                    expected_prev = anchor_v
                    last_hash_seen = anchor_v
                    rows = conn.execute("SELECT * FROM visits ORDER BY id ASC").fetchall()
                    for r in rows:
                        if str(r["prev_hash"]) != expected_prev:
                            visits_tampered = True
                            break
                        calc = _hash_visit_row(
                            int(r["ts"]),
                            str(r["profile"]),
                            str(r["domain"]),
                            str(r["url"]),
                            str(r["title"]),
                            str(r["status"]),
                            str(r["reason"]),
                            str(r["prev_hash"]),
                        )
                        if not hmac.compare_digest(calc, str(r["row_hash"])):
                            visits_tampered = True
                            break
                        expected_prev = str(r["row_hash"])
                        last_hash_seen = expected_prev
                    stored_last_v = _meta_get(conn, "last_visit_hash", "")
                    if stored_last_v and not hmac.compare_digest(stored_last_v, last_hash_seen):
                        visits_tampered = True

                    # Verify security_events chain
                    anchor_s = _meta_get(conn, "sec_anchor_hash", "GENESIS")
                    expected_prev_s = anchor_s
                    last_sec_seen = anchor_s
                    srows = conn.execute("SELECT * FROM security_events ORDER BY id ASC").fetchall()
                    for r in srows:
                        if str(r["prev_hash"]) != expected_prev_s:
                            sec_tampered = True
                            break
                        calc = _hash_sec_row(
                            int(r["ts"]),
                            str(r["event_type"]),
                            str(r["context"]),
                            str(r["details"]),
                            int(r["attempt_num"]),
                            str(r["prev_hash"]),
                        )
                        if not hmac.compare_digest(calc, str(r["row_hash"])):
                            sec_tampered = True
                            break
                        expected_prev_s = str(r["row_hash"])
                        last_sec_seen = expected_prev_s
                    stored_last_s = _meta_get(conn, "last_sec_hash", "")
                    if stored_last_s and not hmac.compare_digest(stored_last_s, last_sec_seen):
                        sec_tampered = True
                finally:
                    conn.close()
            except Exception:
                visits_tampered = True
                sec_tampered = True

        return {
            "ok": not (policy_tampered or visits_tampered or sec_tampered),
            "policyTampered": policy_tampered,
            "visitsTampered": visits_tampered,
            "eventsTampered": sec_tampered,
            "tamperDetected": policy_tampered or visits_tampered or sec_tampered,
        }


# === Profile Status, Initial Setup & PIN Management ===
# Handles first-run onboarding, constant-time PIN verification with lockouts, recovery codes, and profile switches.
def _generate_recovery_code() -> str:
    chars = [secrets.choice(RECOVERY_ALPHABET) for _ in range(8)]
    return "".join(chars[:4]) + "-" + "".join(chars[4:])


def _normalize_recovery(code: str) -> str:
    return re.sub(r"[^A-Z0-9]", "", str(code or "").upper())


def _compute_lockout_seconds(failed_attempts: int) -> int:
    for threshold, sec in LOCKOUT_SCHEDULE:
        if failed_attempts >= threshold:
            return sec
    return 0


def _terminate_profile_session(profile_slug: str, base_dir: Optional[Path] = None) -> None:
    """Gracefully terminate a running browser session for the given Chromium profile slug."""
    safe = re.sub(r"[^a-zA-Z0-9_-]", "", profile_slug or "default") or "default"
    pid_file = _data_dir(base_dir) / f"run-{safe}.pids"
    if not pid_file.is_file():
        return
    try:
        lines = [ln.strip() for ln in pid_file.read_text(encoding="utf-8", errors="ignore").splitlines() if ln.strip()]
    except OSError:
        return
    pids: List[int] = []
    for ln in lines:
        if ln.isdigit():
            pid = int(ln)
            if pid != os.getpid() and pid > 1:
                pids.append(pid)
    for pid in pids:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    try:
        pid_file.unlink()
    except OSError:
        pass


def ensure_child_bookmarks(base_dir: Optional[Path] = None, lang: Optional[str] = None) -> List[Dict[str, Any]]:
    path = _child_bookmarks_path(base_dir)
    if path.is_file():
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
            if isinstance(data, list):
                return data
        except Exception:
            pass
    path.parent.mkdir(parents=True, exist_ok=True)
    bms = _default_child_bookmarks(lang=lang)
    path.write_text(json.dumps(bms, ensure_ascii=False, indent=2), encoding="utf-8")
    try:
        os.chmod(str(path), 0o600)
    except OSError:
        pass
    return bms


def get_active_chromium_profile(base_dir: Optional[Path] = None) -> str:
    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        return "child" if pol.get("activeProfile") == "child" else "default"


def is_internal_bypass_url(url: str) -> bool:
    if _url_guard is not None:
        return _url_guard.is_dangerous_or_internal_url(url, allow_about_blank=True)
    u = re.sub(r"[\x00-\x1f\x7f]+", "", str(url or "")).strip().lower()
    if not u:
        return False
    u = urllib.parse.unquote(urllib.parse.unquote(u)).replace("\\", "/")
    if u.startswith(("about:", "file:", "javascript:", "data:", "blob:", "devtools:", "chrome:", "chrome-untrusted:")) and u != "about:blank":
        return True
    return any(u.startswith(pref) for pref in BLOCKED_INTERNAL_PREFIXES)


def get_status(base_dir: Optional[Path] = None) -> Dict[str, Any]:
    with _CORE_LOCK:
        pol, policy_tampered = _load_policy(base_dir)
        now = int(time.time())
        locked_until = int(pol.get("lockedUntil") or 0)
        locked_rem = max(0, locked_until - now)
        last_review = int(pol.get("lastGuardianReviewAt") or 0)
        last_review_id = int(pol.get("lastGuardianReviewEventId") or 0)

        unread_bypass = 0
        total_failed_pins = 0
        visits_today = 0
        blocked_today = 0
        day_start = now - (now % 86400)

        db_path = _audit_db_path(base_dir)
        if db_path.is_file():
            try:
                conn = _open_audit_db(base_dir)
                try:
                    unread_bypass = int(
                        conn.execute(
                            """
                            SELECT COUNT(*) AS c FROM security_events
                            WHERE id > ? AND event_type IN ('pin_failed', 'pin_lockout', 'bypass_attempt', 'tamper_detected')
                            """,
                            (last_review_id,),
                        ).fetchone()["c"]
                    )
                    total_failed_pins = int(
                        conn.execute(
                            "SELECT COUNT(*) AS c FROM security_events WHERE event_type = 'pin_failed'"
                        ).fetchone()["c"]
                    )
                    visits_today = int(
                        conn.execute(
                            "SELECT COUNT(*) AS c FROM visits WHERE ts >= ?",
                            (day_start,),
                        ).fetchone()["c"]
                    )
                    blocked_today = int(
                        conn.execute(
                            "SELECT COUNT(*) AS c FROM visits WHERE ts >= ? AND status = 'blocked'",
                            (day_start,),
                        ).fetchone()["c"]
                    )
                finally:
                    conn.close()
            except Exception:
                pass

        integrity = verify_audit_integrity(base_dir)
        return {
            "ok": True,
            "setupCompleted": bool(pol.get("setupCompleted", False)),
            "activeProfile": str(pol.get("activeProfile") or "adult"),
            "isChild": pol.get("activeProfile") == "child",
            "chromiumProfile": "child" if pol.get("activeProfile") == "child" else "default",
            "pinConfigured": bool(pol.get("pinConfigured", False)),
            "failedAttempts": int(pol.get("failedAttempts") or 0),
            "lockedUntil": locked_until,
            "lockedRemainingSec": locked_rem,
            "unreadBypassCount": unread_bypass,
            "totalFailedPins": total_failed_pins,
            "visitsToday": visits_today,
            "blockedToday": blocked_today,
            "lastGuardianReviewAt": last_review,
            "logFullUrl": bool(pol.get("logFullUrl", True)),
            "retentionDays": int(pol.get("retentionDays") or 30),
            "blockInternalPages": bool(pol.get("blockInternalPages", True)),
            "tamperDetected": bool(policy_tampered or integrity.get("tamperDetected")),
        }


def complete_initial_setup(
    profile: str,
    pin: str = "",
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Complete first-launch profile selection (Adult or Child with 6-digit guardian PIN)."""
    prof = "child" if str(profile or "").strip().lower() == "child" else "adult"
    pin_clean = str(pin or "").strip()

    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        if pol.get("setupCompleted") and pol.get("pinConfigured"):
            return {"ok": False, "errorCode": "already_configured", "error": "Initial setup already completed; use guardian PIN in TechApps settings."}

        recovery_code = ""
        if prof == "child":
            if not PIN_RE.fullmatch(pin_clean):
                return {"ok": False, "errorCode": "pin_6digits", "error": "PIN must be exactly 6 digits"}
            pin_salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
            rec_salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
            recovery_code = _generate_recovery_code()
            pol["pinConfigured"] = True
            pol["pinSalt"] = pin_salt
            pol["pinIter"] = PBKDF2_ITERATIONS
            pol["pinHash"] = _pbkdf2_hex(pin_clean, pin_salt, PBKDF2_ITERATIONS)
            pol["recoverySalt"] = rec_salt
            pol["recoveryHash"] = _pbkdf2_hex(_normalize_recovery(recovery_code), rec_salt, PBKDF2_ITERATIONS)
            ensure_child_bookmarks(base_dir)
        elif pin_clean:
            if not PIN_RE.fullmatch(pin_clean):
                return {"ok": False, "errorCode": "pin_6digits", "error": "PIN must be exactly 6 digits"}
            pin_salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
            rec_salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
            recovery_code = _generate_recovery_code()
            pol["pinConfigured"] = True
            pol["pinSalt"] = pin_salt
            pol["pinIter"] = PBKDF2_ITERATIONS
            pol["pinHash"] = _pbkdf2_hex(pin_clean, pin_salt, PBKDF2_ITERATIONS)
            pol["recoverySalt"] = rec_salt
            pol["recoveryHash"] = _pbkdf2_hex(_normalize_recovery(recovery_code), rec_salt, PBKDF2_ITERATIONS)

        pol["setupCompleted"] = True
        pol["activeProfile"] = prof
        pol["failedAttempts"] = 0
        pol["lockedUntil"] = 0
        pol["lastGuardianReviewAt"] = int(time.time())

        conn = _open_audit_db(base_dir)
        try:
            ev_id = _append_security_event_conn(conn, "profile_switch", "initial_setup", f"selected={prof}")
            conn.commit()
            pol["lastGuardianReviewEventId"] = ev_id
        finally:
            conn.close()
        _write_policy(pol, base_dir)

        res = get_status(base_dir)
        if recovery_code:
            res["recoveryCode"] = recovery_code
        return res


def verify_pin(
    pin: str,
    context: str = "general",
    base_dir: Optional[Path] = None,
    log_success: bool = True,
) -> Dict[str, Any]:
    """Verify 6-digit guardian PIN with persistent lockout & full audit logging (never logs raw PIN)."""
    pin_clean = str(pin or "").strip()
    ctx = re.sub(r"[^a-zA-Z0-9_.:/-]", "", str(context or "general"))[:80] or "general"

    with _CORE_LOCK:
        pol, policy_tampered = _load_policy(base_dir)
        if not pol.get("pinConfigured") or not pol.get("pinHash") or not pol.get("pinSalt"):
            return {"ok": False, "errorCode": "pin_not_configured", "error": "pin_not_configured", "lockedRemainingSec": 0}

        now = int(time.time())
        locked_until = int(pol.get("lockedUntil") or 0)
        if locked_until > now:
            rem = locked_until - now
            conn = _open_audit_db(base_dir)
            try:
                _append_security_event_conn(
                    conn,
                    "pin_lockout",
                    ctx,
                    f"blocked_during_cooldown={rem}s",
                    attempt_num=int(pol.get("failedAttempts") or 0),
                )
                conn.commit()
            finally:
                conn.close()
            return {
                "ok": False,
                "errorCode": "pin_locked",
                "error": "pin_locked",
                "lockedRemainingSec": rem,
                "failedAttempts": int(pol.get("failedAttempts") or 0),
            }

        is_valid_format = bool(PIN_RE.fullmatch(pin_clean))
        matched = False
        if is_valid_format:
            iters = int(pol.get("pinIter") or PBKDF2_ITERATIONS)
            if iters < PBKDF2_MIN_ITERATIONS:
                iters = PBKDF2_ITERATIONS
            cand_hash = _pbkdf2_hex(pin_clean, str(pol["pinSalt"]), iters)
            matched = hmac.compare_digest(cand_hash, str(pol["pinHash"]))

        conn = _open_audit_db(base_dir)
        try:
            if policy_tampered:
                _append_security_event_conn(conn, "tamper_detected", ctx, "policy_mac_mismatch")

            if matched:
                pol["failedAttempts"] = 0
                pol["lockedUntil"] = 0
                _write_policy(pol, base_dir)
                if log_success:
                    _append_security_event_conn(conn, "pin_success", ctx, f"profile={pol.get('activeProfile')}")
                    conn.commit()
                return {"ok": True, "lockedRemainingSec": 0, "failedAttempts": 0}

            fails = int(pol.get("failedAttempts") or 0) + 1
            pol["failedAttempts"] = fails
            lock_sec = _compute_lockout_seconds(fails)
            if lock_sec > 0:
                pol["lockedUntil"] = now + lock_sec
            else:
                pol["lockedUntil"] = 0
            _write_policy(pol, base_dir)

            detail = "invalid_pin_format" if not is_valid_format else "wrong_6digit_pin"
            _append_security_event_conn(conn, "pin_failed", ctx, detail, attempt_num=fails)
            if lock_sec > 0:
                _append_security_event_conn(conn, "pin_lockout", ctx, f"cooldown={lock_sec}s", attempt_num=fails)
            conn.commit()

            return {
                "ok": False,
                "errorCode": "pin_locked" if lock_sec > 0 else "wrong_pin",
                "error": "pin_locked" if lock_sec > 0 else "wrong_pin",
                "failedAttempts": fails,
                "lockedRemainingSec": lock_sec,
            }
        finally:
            conn.close()


def set_or_change_pin(
    new_pin: str,
    current_pin: str = "",
    recovery_code: str = "",
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Create a 6-digit PIN (if none set) or change existing PIN (requires current PIN or recovery code)."""
    new_clean = str(new_pin or "").strip()
    if not PIN_RE.fullmatch(new_clean):
        return {"ok": False, "errorCode": "pin_6digits", "error": "PIN must be exactly 6 digits"}

    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        used_recovery = False
        if pol.get("pinConfigured"):
            rec_clean = _normalize_recovery(recovery_code)
            if rec_clean:
                if not pol.get("recoveryHash") or not pol.get("recoverySalt"):
                    return {"ok": False, "errorCode": "recovery_not_available", "error": "recovery_not_available"}
                iters = int(pol.get("pinIter") or PBKDF2_ITERATIONS)
                cand = _pbkdf2_hex(rec_clean, str(pol["recoverySalt"]), iters)
                if not hmac.compare_digest(cand, str(pol["recoveryHash"])):
                    conn = _open_audit_db(base_dir)
                    try:
                        _append_security_event_conn(conn, "pin_failed", "recovery_reset", "wrong_recovery_code")
                        conn.commit()
                    finally:
                        conn.close()
                    return {"ok": False, "errorCode": "wrong_recovery_code", "error": "wrong_recovery_code"}
                used_recovery = True
            else:
                ver = verify_pin(current_pin, context="change_pin", base_dir=base_dir)
                if not ver.get("ok"):
                    return ver
                pol, _ = _load_policy(base_dir)

        pin_salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
        rec_salt = base64.b64encode(secrets.token_bytes(16)).decode("ascii")
        new_recovery = _generate_recovery_code()

        pol["pinConfigured"] = True
        pol["pinSalt"] = pin_salt
        pol["pinIter"] = PBKDF2_ITERATIONS
        pol["pinHash"] = _pbkdf2_hex(new_clean, pin_salt, PBKDF2_ITERATIONS)
        pol["recoverySalt"] = rec_salt
        pol["recoveryHash"] = _pbkdf2_hex(_normalize_recovery(new_recovery), rec_salt, PBKDF2_ITERATIONS)
        pol["failedAttempts"] = 0
        pol["lockedUntil"] = 0
        pol["setupCompleted"] = True
        _write_policy(pol, base_dir)

        conn = _open_audit_db(base_dir)
        try:
            ev = "recovery_used" if used_recovery else "pin_changed"
            _append_security_event_conn(conn, ev, "guardian_pin", "pin_updated")
            conn.commit()
        finally:
            conn.close()

        st = get_status(base_dir)
        st["recoveryCode"] = new_recovery
        return st


def switch_profile(
    target_profile: str,
    pin: str = "",
    context: str = "switch_profile",
    terminate_old_session: bool = True,
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Switch between 'adult' and 'child'.

    - adult -> child: requires PIN to be configured, does not require re-entering PIN.
    - child -> adult: ALWAYS verifies 6-digit PIN (and logs failures/lockouts).
    """
    target = "child" if str(target_profile or "").strip().lower() == "child" else "adult"
    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        cur = str(pol.get("activeProfile") or "adult")

        if target == "child":
            if not pol.get("pinConfigured"):
                return {"ok": False, "errorCode": "pin_required_before_child", "error": "pin_required_before_child"}
            ensure_child_bookmarks(base_dir)
            pol["activeProfile"] = "child"
            pol["setupCompleted"] = True
            _write_policy(pol, base_dir)
            conn = _open_audit_db(base_dir)
            try:
                _append_security_event_conn(conn, "profile_switch", context, f"{cur}->child")
                conn.commit()
            finally:
                conn.close()
            if terminate_old_session and cur != "child":
                _terminate_profile_session("default", base_dir)
            return get_status(base_dir)

        # Switching to adult: if currently child (or PIN configured and leaving child), require PIN!
        if cur == "child":
            ver = verify_pin(pin, context=context or "switch_to_adult", base_dir=base_dir)
            if not ver.get("ok"):
                return ver
            pol, _ = _load_policy(base_dir)

        pol["activeProfile"] = "adult"
        pol["setupCompleted"] = True
        _write_policy(pol, base_dir)
        conn = _open_audit_db(base_dir)
        try:
            _append_security_event_conn(conn, "profile_switch", context, f"{cur}->adult")
            conn.commit()
        finally:
            conn.close()
        if terminate_old_session and cur != "adult":
            _terminate_profile_session("child", base_dir)
        return get_status(base_dir)


# === Child Visit Logging, Bypass Recording & Guardian Audit Reports ===
# Logs browsing activity exclusively in Child mode, records bypass attempts, and serves PIN-gated reports.
def record_visit(
    url: str,
    title: str = "",
    status: str = "allowed",
    reason: str = "",
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Record a webpage visit strictly when activeProfile == 'child'. No-op in adult mode."""
    raw_url = str(url or "").strip()
    if not raw_url:
        return {"ok": True, "logged": False}

    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        if pol.get("activeProfile") != "child":
            return {"ok": True, "logged": False, "reason": "adult_profile"}

        lower = raw_url.lower()
        if lower in ("about:blank", "chrome://newtab/", "chrome://newtab"):
            return {"ok": True, "logged": False}

        parsed = None
        scheme = ""
        domain = ""
        if _url_guard is not None:
            scheme, domain = _url_guard.canonical_host_idna(raw_url)
        else:
            try:
                parsed = urllib.parse.urlparse(raw_url)
                scheme = (parsed.scheme or "").lower()
                domain = (parsed.hostname or scheme or "").lower()
                if domain.startswith("www."):
                    domain = domain[4:]
            except Exception:
                domain = ""

        if not domain:
            domain = (scheme or raw_url)[:64]

        safe_scheme = scheme if scheme in ("http", "https") else "https"
        stored_url = raw_url[:1000] if pol.get("logFullUrl", True) else f"{safe_scheme}://{domain}/"
        if _url_guard is not None:
            stored_title = _url_guard.strip_control_and_bidi(title, max_len=200)
        else:
            stored_title = re.sub(r"[\x00-\x1f\x7f]+", " ", str(title or "")).strip()[:200]
        st = "blocked" if status == "blocked" else "allowed"
        rsn = str(reason or "")[:80]
        now = int(time.time())

        conn = _open_audit_db(base_dir)
        try:
            # Deduplicate rapid updates for the exact same URL/status within 10 seconds
            last = conn.execute("SELECT id, ts, url, title, status FROM visits ORDER BY id DESC LIMIT 1").fetchone()
            if last and str(last["url"]) == stored_url and str(last["status"]) == st and (now - int(last["ts"])) <= 10:
                return {"ok": True, "logged": False, "dedup": True}

            prev_hash = _meta_get(conn, "last_visit_hash", "GENESIS")
            row_hash = _hash_visit_row(now, "child", domain, stored_url, stored_title, st, rsn, prev_hash)
            conn.execute(
                """
                INSERT INTO visits (ts, profile, domain, url, title, status, reason, prev_hash, row_hash)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (now, "child", domain[:180], stored_url, stored_title, st, rsn, prev_hash, row_hash),
            )
            _meta_set(conn, "last_visit_hash", row_hash)
            _prune_old_records(conn, int(pol.get("retentionDays") or 30))
            conn.commit()
            return {"ok": True, "logged": True, "domain": domain, "status": st}
        finally:
            conn.close()


def record_bypass_attempt(
    context: str,
    details: str = "",
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Record a suspected bypass attempt (e.g. chrome://settings, chrome://extensions) in child mode."""
    ctx = re.sub(r"[^a-zA-Z0-9_.:/-]", "", str(context or "bypass"))[:80] or "bypass"
    det = re.sub(r"[\x00-\x1f\x7f]+", " ", str(details or "")).strip()[:360]
    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        conn = _open_audit_db(base_dir)
        try:
            _append_security_event_conn(conn, "bypass_attempt", ctx, det)
            _prune_old_records(conn, int(pol.get("retentionDays") or 30))
            conn.commit()
        finally:
            conn.close()
        return {"ok": True, "recorded": True}


def get_audit_report(
    pin: str,
    filter_type: str = "all",
    limit: int = 120,
    mark_reviewed: bool = True,
    base_dir: Optional[Path] = None,
    log_auth: bool = False,
) -> Dict[str, Any]:
    """Return guardian audit report (visits + PIN/bypass attempts + integrity status). Requires valid PIN."""
    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        if pol.get("pinConfigured"):
            ver = verify_pin(pin, context="view_audit_logs", base_dir=base_dir, log_success=log_auth)
            if not ver.get("ok"):
                return ver
            pol, _ = _load_policy(base_dir)

        lim = max(10, min(500, int(limit or 120)))
        flt = str(filter_type or "all").lower()
        integrity = verify_audit_integrity(base_dir)

        visits: List[Dict[str, Any]] = []
        sec_events: List[Dict[str, Any]] = []
        top_domains: List[Dict[str, Any]] = []
        summary: Dict[str, Any] = {
            "failedPinCount": 0,
            "lockoutCount": 0,
            "bypassCount": 0,
            "pinSuccessCount": 0,
            "totalVisits": 0,
            "blockedVisits": 0,
            "unreadBypassBeforeReview": 0,
        }

        last_review_id = int(pol.get("lastGuardianReviewEventId") or 0)
        max_sec_id = last_review_id
        conn = _open_audit_db(base_dir)
        try:
            summary["failedPinCount"] = int(
                conn.execute("SELECT COUNT(*) AS c FROM security_events WHERE event_type = 'pin_failed'").fetchone()["c"]
            )
            summary["lockoutCount"] = int(
                conn.execute("SELECT COUNT(*) AS c FROM security_events WHERE event_type = 'pin_lockout'").fetchone()["c"]
            )
            summary["bypassCount"] = int(
                conn.execute("SELECT COUNT(*) AS c FROM security_events WHERE event_type = 'bypass_attempt'").fetchone()["c"]
            )
            summary["pinSuccessCount"] = int(
                conn.execute("SELECT COUNT(*) AS c FROM security_events WHERE event_type = 'pin_success'").fetchone()["c"]
            )
            summary["totalVisits"] = int(
                conn.execute("SELECT COUNT(*) AS c FROM visits").fetchone()["c"]
            )
            summary["blockedVisits"] = int(
                conn.execute("SELECT COUNT(*) AS c FROM visits WHERE status = 'blocked'").fetchone()["c"]
            )
            summary["unreadBypassBeforeReview"] = int(
                conn.execute(
                    """
                    SELECT COUNT(*) AS c FROM security_events
                    WHERE id > ? AND event_type IN ('pin_failed', 'pin_lockout', 'bypass_attempt', 'tamper_detected')
                    """,
                    (last_review_id,),
                ).fetchone()["c"]
            )
            max_row = conn.execute("SELECT COALESCE(MAX(id), 0) AS m FROM security_events").fetchone()
            max_sec_id = int(max_row["m"]) if max_row else last_review_id

            if flt in ("all", "visits", "blocked"):
                if flt == "blocked":
                    rows = conn.execute(
                        "SELECT id, ts, domain, url, title, status, reason FROM visits WHERE status = 'blocked' ORDER BY id DESC LIMIT ?",
                        (lim,),
                    ).fetchall()
                else:
                    rows = conn.execute(
                        "SELECT id, ts, domain, url, title, status, reason FROM visits ORDER BY id DESC LIMIT ?",
                        (lim,),
                    ).fetchall()
                visits = [dict(r) for r in rows]

            if flt in ("all", "security", "bypass"):
                if flt == "bypass":
                    srows = conn.execute(
                        """
                        SELECT id, ts, event_type, context, details, attempt_num
                        FROM security_events
                        WHERE event_type IN ('pin_failed', 'pin_lockout', 'bypass_attempt', 'tamper_detected')
                        ORDER BY id DESC LIMIT ?
                        """,
                        (lim,),
                    ).fetchall()
                else:
                    srows = conn.execute(
                        "SELECT id, ts, event_type, context, details, attempt_num FROM security_events ORDER BY id DESC LIMIT ?",
                        (lim,),
                    ).fetchall()
                sec_events = [dict(r) for r in srows]

            drows = conn.execute(
                """
                SELECT domain, COUNT(*) AS cnt, MAX(ts) AS lastTs
                FROM visits
                GROUP BY domain
                ORDER BY cnt DESC, lastTs DESC
                LIMIT 12
                """
            ).fetchall()
            top_domains = [dict(r) for r in drows]
        finally:
            conn.close()

        if mark_reviewed:
            pol["lastGuardianReviewAt"] = int(time.time())
            pol["lastGuardianReviewEventId"] = max_sec_id
            _write_policy(pol, base_dir)

        return {
            "ok": True,
            "summary": summary,
            "integrity": integrity,
            "visits": visits,
            "securityEvents": sec_events,
            "topDomains": top_domains,
        }


def clear_audit_logs(pin: str, base_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Clear audit history and reset hash chains. Requires valid guardian PIN."""
    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        if pol.get("pinConfigured"):
            ver = verify_pin(pin, context="clear_audit_logs", base_dir=base_dir)
            if not ver.get("ok"):
                return ver
            pol, _ = _load_policy(base_dir)

        conn = _open_audit_db(base_dir)
        try:
            conn.execute("DELETE FROM visits")
            conn.execute("DELETE FROM security_events")
            _meta_set(conn, "visit_anchor_hash", "GENESIS")
            _meta_set(conn, "last_visit_hash", "GENESIS")
            _meta_set(conn, "sec_anchor_hash", "GENESIS")
            _meta_set(conn, "last_sec_hash", "GENESIS")
            ev_id = _append_security_event_conn(conn, "logs_cleared", "guardian_action", "cleared_by_guardian")
            conn.commit()
        finally:
            conn.close()

        pol["lastGuardianReviewAt"] = int(time.time())
        pol["lastGuardianReviewEventId"] = ev_id
        _write_policy(pol, base_dir)
        return {"ok": True}


def update_parental_settings(
    pin: str,
    patch: Dict[str, Any],
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    """Update parental control policy options (requires PIN when PIN is configured)."""
    with _CORE_LOCK:
        pol, _ = _load_policy(base_dir)
        if pol.get("pinConfigured"):
            ver = verify_pin(pin, context="update_parental_settings", base_dir=base_dir, log_success=False)
            if not ver.get("ok"):
                return ver
            pol, _ = _load_policy(base_dir)

        if isinstance(patch, dict):
            if "logFullUrl" in patch:
                pol["logFullUrl"] = bool(patch["logFullUrl"])
            if "blockInternalPages" in patch:
                pol["blockInternalPages"] = bool(patch["blockInternalPages"])
            if "retentionDays" in patch:
                try:
                    rd = int(patch["retentionDays"])
                    if rd in (7, 14, 30, 90):
                        pol["retentionDays"] = rd
                except Exception:
                    pass

        _write_policy(pol, base_dir)
        return get_status(base_dir)
