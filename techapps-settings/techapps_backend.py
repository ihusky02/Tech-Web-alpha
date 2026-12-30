#!/usr/bin/env python3
# Pluggable Sailfish OS System Settings hub backend that discovers installed Tech-* app
# manifests in apps.d/, queries their summary helpers, and returns metadata to TechAppsSettings.qml.
"""techapps_backend.py - Pluggable Sailfish OS System Settings hub backend for TechApps.

Dynamically discovers installed Tech-* application plugins registered in:
  /usr/share/techapps-settings/apps.d/*.json

Any Tech suite app installed on the device installs this shared hub (if missing or older)
and registers its own JSON manifest + dedicated Silica QML page + Python helper in apps.d/.
Pure Python 3 standard library only.
"""

from __future__ import annotations

import importlib
import json
import os
import sys
from pathlib import Path
from typing import Any, Dict, List

# === Hub Paths & Asset Lookup Helpers ===
# Defines hub directories and resolves installed app hicolor icons and runtime/system versions.
BASE_DIR = Path(__file__).resolve().parent
APPS_D_DIR = BASE_DIR / "apps.d"
SHARE_DIR = Path.home() / ".local" / "share"


def _find_app_icon(package_name: str) -> str:
    if not package_name:
        return ""
    for sz in ("172x172", "128x128", "108x108", "86x86"):
        p = f"/usr/share/icons/hicolor/{sz}/apps/{package_name}.png"
        if os.path.isfile(p):
            return p
    return ""


def _read_version(package_name: str) -> str:
    if not package_name:
        return ""
    candidates = (
        SHARE_DIR / package_name / "runtime" / "VERSION",
        Path("/usr/share") / package_name / "VERSION",
    )
    for p in candidates:
        try:
            if p.is_file():
                v = p.read_text(encoding="utf-8").strip()
                if v:
                    return v
        except Exception:
            pass
    return ""


# === Plugin Manifest Loader & Overview API ===
# Parses apps.d/*.json manifests, calls each plugin's summary helper, and builds the sorted overview.
def _load_plugin_meta(manifest_path: Path) -> Dict[str, Any] | None:
    try:
        meta = json.loads(manifest_path.read_text(encoding="utf-8"))
    except Exception:
        return None
    if not isinstance(meta, dict):
        return None

    app_id = str(meta.get("id") or "").strip()
    name = str(meta.get("name") or "").strip()
    page = str(meta.get("page") or "").strip()
    package = str(meta.get("package") or "").strip()
    if not app_id or not name or not page:
        return None

    # Only show apps whose package directory is currently installed on this system
    if package and not (Path("/usr/share") / package).is_dir():
        return None

    page_path = APPS_D_DIR / page
    if not page_path.is_file():
        return None

    version = _read_version(package)
    summary = str(meta.get("defaultSummary") or "")

    helper_name = str(meta.get("helper") or "").strip()
    summary_fn = str(meta.get("summary_fn") or "get_summary").strip()
    if helper_name:
        try:
            apps_d_str = str(APPS_D_DIR)
            if apps_d_str not in sys.path:
                sys.path.insert(0, apps_d_str)
            mod = importlib.import_module(helper_name)
            mod = importlib.reload(mod)
            fn = getattr(mod, summary_fn, None)
            if callable(fn):
                res = fn()
                if isinstance(res, dict):
                    if res.get("summary"):
                        summary = str(res["summary"])
                    if res.get("version"):
                        version = str(res["version"])
                elif isinstance(res, str) and res:
                    summary = res
        except Exception:
            pass

    icon = str(meta.get("icon") or "") or _find_app_icon(package)
    try:
        order = int(meta.get("order", 100))
    except Exception:
        order = 100

    return {
        "id": app_id,
        "appId": str(meta.get("appId") or "").strip(),
        "order": order,
        "name": name,
        "package": package,
        "version": version or "0.1.0",
        "icon": icon,
        "accent": str(meta.get("accent") or "#00e5ff"),
        "summary": summary,
        "page": page,
        "pageUrl": "file://" + str(page_path),
    }


def get_hub_version() -> str:
    vf = BASE_DIR / "HUB_VERSION"
    try:
        if vf.is_file():
            return vf.read_text(encoding="utf-8").strip() or "1.0.0"
    except Exception:
        pass
    return "1.0.0"


def get_overview() -> Dict[str, Any]:
    apps: List[Dict[str, Any]] = []
    seen_ids = set()
    if APPS_D_DIR.is_dir():
        for mf in sorted(APPS_D_DIR.glob("*.json")):
            entry = _load_plugin_meta(mf)
            if entry and entry["id"] not in seen_ids:
                seen_ids.add(entry["id"])
                apps.append(entry)
    apps.sort(key=lambda x: (x.get("order", 100), x.get("name", "").lower()))
    return {
        "ok": True,
        "hubVersion": get_hub_version(),
        "count": len(apps),
        "apps": apps,
    }
