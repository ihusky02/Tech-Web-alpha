#!/usr/bin/env python3
# Drop-in TechApps Settings plugin helper for Tech-Web; bridges Sailfish OS System Settings
# with Tech-Web's graphics, DRM, search engine, site permissions, and PIN-gated Parental Controls.
"""techweb_settings_helper.py - Drop-in TechApps Settings plugin helper for Tech-Web.

Hosts unified Tech-Web settings including Parental Control, Adult/Child profiles,
6-digit guardian PIN management, and visited-sites / bypass-attempt audit logs.
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
from pathlib import Path
from typing import Any, Dict, Optional, Tuple

# === Paths, Defaults & Dynamic Module Loaders ===
# Locates Tech-Web user files and dynamically imports search_engines.py and parental_core.py.
TW_DATA = Path.home() / ".local" / "share" / "harbour-tech-web"
TW_SETTINGS = TW_DATA / "settings.json"
TW_GPU = TW_DATA / "gpu_profile.json"
TW_CHANNEL = TW_DATA / "update_channel"
TW_CRASH = TW_DATA / "gpu_crash_count"
TW_WIDEVINE_SO = TW_DATA / "engine" / "widevine" / "_platform_specific" / "linux_arm64" / "libwidevinecdm.so"
TW_CHROMIUM = TW_DATA / "engine" / "rootfs" / "usr" / "bin" / "chromium"
TW_SYS = Path("/usr/share/harbour-tech-web")

TW_PERM_DEFAULTS: Dict[str, int] = {
    "geolocation": 3,
    "media_stream_camera": 3,
    "media_stream_mic": 3,
    "sensors": 2,
    "notifications": 2,
    "clipboard": 3,
}

_PARENTAL_MOD: Any = None
_SEARCH_MOD: Any = None

_FALLBACK_SEARCH_ENGINES = [
    {"id": "google", "name": "Google"},
    {"id": "duckduckgo", "name": "DuckDuckGo"},
    {"id": "startpage", "name": "Startpage"},
    {"id": "brave", "name": "Brave Search"},
    {"id": "ecosia", "name": "Ecosia"},
    {"id": "qwant", "name": "Qwant"},
    {"id": "bing", "name": "Bing"},
]


def _load_search_engines():
    global _SEARCH_MOD
    if _SEARCH_MOD is not None:
        return _SEARCH_MOD
    here = Path(__file__).resolve().parent
    candidates = [
        TW_DATA / "runtime" / "python" / "search_engines.py",
        TW_SYS / "python" / "search_engines.py",
        here.parent.parent / "python" / "search_engines.py",
        here / "search_engines.py",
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


def _load_parental_core():
    global _PARENTAL_MOD
    if _PARENTAL_MOD is not None:
        return _PARENTAL_MOD
    here = Path(__file__).resolve().parent
    candidates = [
        TW_DATA / "runtime" / "python" / "parental_core.py",
        TW_SYS / "python" / "parental_core.py",
        here.parent.parent / "python" / "parental_core.py",
        here / "parental_core.py",
    ]
    for cand in candidates:
        if cand.is_file():
            try:
                spec = importlib.util.spec_from_file_location("techweb_parental_core", str(cand))
                if spec and spec.loader:
                    mod = importlib.util.module_from_spec(spec)
                    spec.loader.exec_module(mod)
                    _PARENTAL_MOD = mod
                    return mod
            except Exception:
                continue
    return None


# === JSON, Version, Channel & Locale Helpers ===
# Provides atomic JSON reads/writes, release version lookup, update-channel files, and locale detection.
def _data_dir() -> Path:
    env_override = os.environ.get("TECHWEB_DATA_DIR")
    if env_override:
        return Path(env_override)
    return TW_DATA


def _read_json(path: Path, default: Any) -> Any:
    try:
        if path.is_file():
            with open(path, "r", encoding="utf-8") as f:
                return json.load(f)
    except Exception:
        pass
    return default


def _write_json(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def _read_ver() -> str:
    d = _data_dir()
    for p in (d / "runtime" / "VERSION", TW_SYS / "VERSION", Path(__file__).resolve().parent.parent.parent / "VERSION"):
        try:
            if p.is_file():
                v = p.read_text(encoding="utf-8").strip()
                if v:
                    return v
        except Exception:
            pass
    return "0.2.7"


def _read_channel() -> str:
    ch_path = _data_dir() / "update_channel"
    try:
        if ch_path.is_file():
            v = ch_path.read_text(encoding="utf-8").strip().lower()
            if v in ("stable", "alpha"):
                return v
    except Exception:
        pass
    return "stable"


def _write_channel(channel: str) -> str:
    ch = "alpha" if str(channel).strip().lower() == "alpha" else "stable"
    ch_path = _data_dir() / "update_channel"
    ch_path.parent.mkdir(parents=True, exist_ok=True)
    ch_path.write_text(ch + "\n", encoding="utf-8")
    return ch


_PROFILE_LABELS: Dict[str, Tuple[str, str]] = {
    "pl": ("Dziecko 🔒", "Dorosły"),
    "en": ("Child 🔒", "Adult"),
    "de": ("Kind 🔒", "Erwachsener"),
    "fr": ("Enfant 🔒", "Adulte"),
    "es": ("Niño 🔒", "Adulto"),
}


def get_system_language() -> str:
    pc = _load_parental_core()
    if pc is not None and hasattr(pc, "get_system_language"):
        try:
            return str(pc.get_system_language())
        except Exception:
            pass
    for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
        val = (os.environ.get(var) or "").strip()
        if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
            code = re.split(r"[_.\-:@]", val)[0].lower()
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
                            code = re.split(r"[_.\-:@]", raw)[0].lower()
                            if len(code) == 2 and code.isalpha():
                                return code
        except OSError:
            pass
    return "en"


# === Settings Read/Write API ===
# Exposes combined browser/GPU/DRM/permission/search settings with PIN enforcement in Child mode.
def get_parental_status() -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {
            "ok": False,
            "error": "parental_core_unavailable",
            "setupCompleted": True,
            "activeProfile": "adult",
            "isChild": False,
            "pinConfigured": False,
            "lockedRemainingSec": 0,
            "unreadBypassCount": 0,
            "totalFailedPins": 0,
            "visitsToday": 0,
            "blockedToday": 0,
            "logFullUrl": True,
            "retentionDays": 30,
            "blockInternalPages": True,
            "tamperDetected": False,
        }
    return pc.get_status(_data_dir())


def get_settings() -> Dict[str, Any]:
    d = _data_dir()
    settings = _read_json(d / "settings.json", {})
    if not isinstance(settings, dict):
        settings = {}
    gpu_prof = _read_json(d / "gpu_profile.json", {})
    if not isinstance(gpu_prof, dict):
        gpu_prof = {}
    saved_perms = settings.get("sitePermissions") if isinstance(settings.get("sitePermissions"), dict) else {}
    perms: Dict[str, int] = {}
    for k, dv in TW_PERM_DEFAULTS.items():
        try:
            v = int(saved_perms.get(k, dv))
        except Exception:
            v = dv
        perms[k] = v if v in (1, 2, 3) else dv

    widevine_so = d / "engine" / "widevine" / "_platform_specific" / "linux_arm64" / "libwidevinecdm.so"
    chromium_bin = d / "engine" / "rootfs" / "usr" / "bin" / "chromium"

    se_mod = _load_search_engines()
    sys_lang = get_system_language()
    if se_mod is not None:
        se_info = se_mod.get_configured_search_engine(d, lang=sys_lang)
        se_id = str(se_info.get("engineId") or "google")
        se_name = str(se_info.get("name") or "Google")
        se_configured = bool(se_info.get("configured", False))
        se_list = se_info.get("engines") or _FALLBACK_SEARCH_ENGINES
    else:
        valid_ids = {e["id"]: e["name"] for e in _FALLBACK_SEARCH_ENGINES}
        raw_se = str(settings.get("searchEngine") or "").strip().lower()
        se_id = raw_se if raw_se in valid_ids else "google"
        se_name = valid_ids[se_id]
        se_configured = bool(settings.get("searchEngineConfigured", False)) or (raw_se in valid_ids)
        se_list = list(_FALLBACK_SEARCH_ENGINES)

    return {
        "ok": True,
        "version": _read_ver(),
        "systemLang": sys_lang,
        "engineInstalled": chromium_bin.is_file() and os.access(str(chromium_bin), os.X_OK),
        "searchEngine": se_id,
        "searchEngineName": se_name,
        "searchEngineConfigured": se_configured,
        "searchEngines": se_list,
        "gpuModel": str(gpu_prof.get("gpuModel") or "Unknown"),
        "gpuMode": str(settings.get("gpuMode") or gpu_prof.get("preferredMode") or "auto"),
        "effectiveMode": str(gpu_prof.get("effectiveMode") or "software"),
        "recommendedMode": str(gpu_prof.get("recommendedMode") or "software"),
        "scaleOverride": float(settings.get("scaleOverride") or 0.0),
        "scaleFactor": float(gpu_prof.get("scaleFactor") or 3.0),
        "defaultUa": str(settings.get("defaultUa") or gpu_prof.get("defaultUa") or "mobile"),
        "drmInstalled": widevine_so.is_file(),
        "drmEnabled": bool(settings.get("drmEnabled", False)) and widevine_so.is_file(),
        "sitePermissions": perms,
        "updateChannel": _read_channel(),
        "crashFallbackCount": int(gpu_prof.get("crashFallbackCount") or 0),
        "parental": get_parental_status(),
    }


def save_settings(patch: Dict[str, Any], pin: str = "") -> Dict[str, Any]:
    d = _data_dir()
    pc = _load_parental_core()
    if pc is not None:
        pst = pc.get_status(d)
        if pst.get("isChild"):
            ver = pc.verify_pin(pin, context="techapps_save_settings", base_dir=d, log_success=False)
            if not ver.get("ok"):
                res = get_settings()
                res["ok"] = False
                res["error"] = ver.get("error") or "guardian_pin_required"
                res["lockedRemainingSec"] = int(ver.get("lockedRemainingSec") or 0)
                return res

    settings = _read_json(d / "settings.json", {})
    if not isinstance(settings, dict):
        settings = {}
    gpu_prof = _read_json(d / "gpu_profile.json", {})
    if not isinstance(gpu_prof, dict):
        gpu_prof = {}

    widevine_so = d / "engine" / "widevine" / "_platform_specific" / "linux_arm64" / "libwidevinecdm.so"
    crash_file = d / "gpu_crash_count"

    if isinstance(patch, dict):
        if "gpuMode" in patch and patch["gpuMode"] in ("auto", "accelerated", "safe_gles", "software"):
            mode = str(patch["gpuMode"])
            settings["gpuMode"] = mode
            gpu_prof["preferredMode"] = mode
            gpu_prof["effectiveMode"] = str(gpu_prof.get("recommendedMode") or "software") if mode == "auto" else mode
            if crash_file.is_file():
                try:
                    crash_file.unlink()
                except OSError:
                    pass
            gpu_prof["crashFallbackCount"] = 0

        if "scaleOverride" in patch:
            try:
                sc = float(patch["scaleOverride"])
            except Exception:
                sc = 0.0
            if 1.0 <= sc <= 3.5:
                settings["scaleOverride"] = round(sc, 2)
                gpu_prof["scaleFactor"] = round(sc, 2)
            else:
                settings.pop("scaleOverride", None)
                gpu_prof["scaleFactor"] = float(gpu_prof.get("autoScaleFactor") or 3.0)

        if "searchEngine" in patch:
            raw_se = str(patch["searchEngine"] or "").strip().lower()
            se_mod = _load_search_engines()
            valid = se_mod.is_valid_engine_id(raw_se) if se_mod is not None else any(e["id"] == raw_se for e in _FALLBACK_SEARCH_ENGINES)
            if valid:
                settings["searchEngine"] = raw_se
                settings["searchEngineConfigured"] = True

        if "defaultUa" in patch and patch["defaultUa"] in ("mobile", "desktop"):
            settings["defaultUa"] = str(patch["defaultUa"])
            gpu_prof["defaultUa"] = str(patch["defaultUa"])

        if "drmEnabled" in patch:
            settings["drmEnabled"] = bool(patch["drmEnabled"]) and widevine_so.is_file()

        if "sitePermissions" in patch and isinstance(patch["sitePermissions"], dict):
            cur_p = settings.get("sitePermissions") if isinstance(settings.get("sitePermissions"), dict) else dict(TW_PERM_DEFAULTS)
            for k, dv in TW_PERM_DEFAULTS.items():
                if k in patch["sitePermissions"]:
                    try:
                        v = int(patch["sitePermissions"][k])
                    except Exception:
                        v = dv
                    if v in (1, 2, 3):
                        cur_p[k] = v
            settings["sitePermissions"] = cur_p

        if "updateChannel" in patch:
            _write_channel(str(patch["updateChannel"]))

    _write_json(d / "settings.json", settings)
    if gpu_prof:
        _write_json(d / "gpu_profile.json", gpu_prof)
    return get_settings()


# === Guardian PIN, Profile Switching, Audit Logs & Hub Summary ===
# Wraps parental_core guardian operations for QML and formats the localized TechApps hub summary.
def unlock_guardian(pin: str) -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {"ok": False, "error": "parental_core_unavailable"}
    d = _data_dir()
    ver = pc.verify_pin(pin, context="techapps_guardian_unlock", base_dir=d, log_success=True)
    if not ver.get("ok"):
        ver["parental"] = pc.get_status(d)
        return ver
    return {
        "ok": True,
        "parental": pc.get_status(d),
    }


def setup_or_change_pin(new_pin: str, current_pin: str = "", recovery_code: str = "") -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {"ok": False, "error": "parental_core_unavailable"}
    return pc.set_or_change_pin(new_pin, current_pin=current_pin, recovery_code=recovery_code, base_dir=_data_dir())


def switch_profile(target_profile: str, pin: str = "") -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {"ok": False, "error": "parental_core_unavailable"}
    return pc.switch_profile(target_profile, pin=pin, context="techapps_switch_profile", base_dir=_data_dir())


def get_audit_report(pin: str, filter_type: str = "all", limit: int = 150, mark_reviewed: bool = True) -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {"ok": False, "error": "parental_core_unavailable"}
    return pc.get_audit_report(
        pin,
        filter_type=filter_type,
        limit=limit,
        mark_reviewed=mark_reviewed,
        base_dir=_data_dir(),
        log_auth=False,
    )


def clear_audit_logs(pin: str) -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {"ok": False, "error": "parental_core_unavailable"}
    return pc.clear_audit_logs(pin, base_dir=_data_dir())


def update_parental_settings(pin: str, patch: Dict[str, Any]) -> Dict[str, Any]:
    pc = _load_parental_core()
    if pc is None:
        return {"ok": False, "error": "parental_core_unavailable"}
    return pc.update_parental_settings(pin, patch, base_dir=_data_dir())


def get_summary() -> Dict[str, str]:
    tw = get_settings()
    lang = str(tw.get("systemLang") or get_system_language() or "en").lower()
    child_lbl, adult_lbl = _PROFILE_LABELS.get(lang, _PROFILE_LABELS["en"])
    gpu_lbl = tw.get("effectiveMode") or tw.get("gpuMode") or "auto"
    p = tw.get("parental") or {}
    prof_lbl = child_lbl if p.get("isChild") else adult_lbl
    unread = int(p.get("unreadBypassCount") or 0)
    alert_part = f" • ⚠ {unread}" if unread > 0 else ""
    return {
        "version": tw["version"],
        "summary": f"{prof_lbl}{alert_part} • GPU: {gpu_lbl} • {tw.get('scaleFactor', 3.0)}x",
    }
