#!/usr/bin/env python3
# Persistent bookmarks and folders storage module for Tech-Web, supporting E2EE sync tombstones,
# explicit user folders, and root-level standalone bookmarks.
"""bookmarks_store.py - Shared bookmarks & folders store for Tech-Web.

Keeps 100% compatibility with bookmarks.json (including Google Drive E2EE sync
tombstones `deleted: True`) while persisting explicit user folders in
bookmark_folders.json so both folders (grouping websites) and standalone
websites (root level, `folder: ""`) work cleanly.
"""

from __future__ import annotations

import json
import os
import re
import secrets
import time
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, Optional

try:
    import url_guard as _url_guard
except Exception:
    _url_guard = None

# === Constants & Default Seed Bookmarks ===
# Declares URL/control-character regexes and initial bookmarks created on first launch.
APP_NAME = "harbour-tech-web"
_HTTP_SCHEME_RE = re.compile(r"^https?://", re.IGNORECASE)
_ANY_SCHEME_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.-]*:")
_CTRL_RE = re.compile(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")

DEFAULT_BOOKMARKS: List[Dict[str, Any]] = [
    {
        "id": "bm_google",
        "title": "Google",
        "url": "https://www.google.com",
        "folder": "",
        "updatedAt": 1700000000,
    },
    {
        "id": "bm_ytm",
        "title": "YouTube Music",
        "url": "https://music.youtube.com",
        "folder": "",
        "updatedAt": 1700000001,
    },
    {
        "id": "bm_sfos",
        "title": "Sailfish OS Forum",
        "url": "https://forum.sailfishos.org",
        "folder": "",
        "updatedAt": 1700000002,
    },
    {
        "id": "bm_gh",
        "title": "GitHub",
        "url": "https://github.com",
        "folder": "",
        "updatedAt": 1700000003,
    },
]


# === Storage Paths, Atomic JSON I/O & Sanitization ===
# Resolves user data paths, performs atomic 0600 JSON writes, and cleans titles/URLs/folder lists.
def _data_dir(base_dir: Optional[Path] = None) -> Path:
    if base_dir is not None:
        return Path(base_dir)
    env_override = os.environ.get("TECHWEB_DATA_DIR")
    if env_override:
        return Path(env_override)
    return Path.home() / ".local" / "share" / APP_NAME


def _bookmarks_path(base_dir: Optional[Path] = None) -> Path:
    return _data_dir(base_dir) / "bookmarks.json"


def _folders_path(base_dir: Optional[Path] = None) -> Path:
    return _data_dir(base_dir) / "bookmark_folders.json"


def _read_json(path: Path, default: Any) -> Any:
    try:
        if path.is_file():
            return json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        pass
    return default


def _write_json(path: Path, data: Any, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix(path.suffix + ".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    try:
        os.chmod(str(tmp), mode)
    except OSError:
        pass
    os.replace(str(tmp), str(path))


def _clean_text(val: Any, max_len: int = 64) -> str:
    s = _CTRL_RE.sub(" ", str(val or ""))
    return re.sub(r"\s+", " ", s).strip()[:max_len]


def _clean_url(raw: str) -> str:
    s = _CTRL_RE.sub("", str(raw or "")).strip()
    if not s:
        return ""
    if _url_guard is not None and _url_guard.is_dangerous_or_internal_url(s, allow_about_blank=False):
        return ""
    if _HTTP_SCHEME_RE.match(s):
        if _url_guard is not None:
            return _url_guard.sanitize_http_url(s)
        try:
            p = urllib.parse.urlsplit(s)
            return s if p.scheme.lower() in ("http", "https") and p.hostname else ""
        except ValueError:
            return ""
    if _ANY_SCHEME_RE.match(s):
        # Reject non-HTTP(S) schemes (javascript:, file:, data:, chrome:, etc.)
        return ""
    if " " not in s and "." in s:
        cand = "https://" + s
        return _url_guard.sanitize_http_url(cand) if _url_guard is not None else cand
    return ""


def _load_bookmarks_raw(base_dir: Optional[Path] = None) -> List[Dict[str, Any]]:
    p = _bookmarks_path(base_dir)
    bms = _read_json(p, None)
    if not isinstance(bms, list):
        bms = [dict(b) for b in DEFAULT_BOOKMARKS]
        _write_json(p, bms, mode=0o600)
    return [b for b in bms if isinstance(b, dict)]


def _load_folders_raw(base_dir: Optional[Path] = None) -> List[Dict[str, Any]]:
    p = _folders_path(base_dir)
    raw = _read_json(p, None)
    if not isinstance(raw, list):
        return []
    out: List[Dict[str, Any]] = []
    seen = set()
    for item in raw:
        if not isinstance(item, dict):
            continue
        name = _clean_text(item.get("name"), 48)
        if not name or name.lower() in seen:
            continue
        seen.add(name.lower())
        out.append({
            "id": str(item.get("id") or ("fld_" + secrets.token_hex(4))),
            "name": name,
            "updatedAt": int(item.get("updatedAt") or int(time.time())),
        })
    return out


def _save_folders_raw(folders: List[Dict[str, Any]], base_dir: Optional[Path] = None) -> None:
    _write_json(_folders_path(base_dir), folders, mode=0o600)


def _match_folder_name(folder_name: str, folders: List[Dict[str, Any]]) -> str:
    clean = _clean_text(folder_name, 48)
    if not clean:
        return ""
    low = clean.lower()
    for f in folders:
        if f["name"].lower() == low:
            return f["name"]
    return ""


# === Bookmarks Tree Query & CRUD Operations ===
# Exposes tree retrieval, folder creation/deletion, and bookmark add/move/soft-delete APIs.
def get_bookmarks_tree(
    base_dir: Optional[Path] = None,
    child_bookmarks: Optional[List[Dict[str, Any]]] = None,
) -> Dict[str, Any]:
    """Return structured folders + standalone root bookmarks + per-folder bookmark map."""
    if child_bookmarks is not None:
        active = [dict(b) for b in child_bookmarks if isinstance(b, dict) and not b.get("deleted")]
        return {
            "ok": True,
            "readOnly": True,
            "folders": [],
            "bookmarks": active,
            "rootBookmarks": active,
            "folderBookmarks": {},
        }

    raw_bms = _load_bookmarks_raw(base_dir)
    active = [dict(b) for b in raw_bms if not b.get("deleted") and str(b.get("url") or "").strip()]
    folders = _load_folders_raw(base_dir)
    folder_names = {f["name"].lower(): f["name"] for f in folders}

    folder_map: Dict[str, List[Dict[str, Any]]] = {f["name"]: [] for f in folders}
    root_bms: List[Dict[str, Any]] = []

    for bm in active:
        raw_f = _clean_text(bm.get("folder"), 48)
        canonical = folder_names.get(raw_f.lower(), "") if raw_f else ""
        entry = {
            "id": str(bm.get("id") or ""),
            "title": _clean_text(bm.get("title") or bm.get("url"), 80),
            "url": str(bm.get("url") or "").strip(),
            "folder": canonical,
            "updatedAt": int(bm.get("updatedAt") or 0),
        }
        if canonical:
            folder_map[canonical].append(entry)
        else:
            root_bms.append(entry)

    folder_summary = [
        {
            "id": f["id"],
            "name": f["name"],
            "count": len(folder_map.get(f["name"], [])),
        }
        for f in folders
    ]

    return {
        "ok": True,
        "readOnly": False,
        "folders": folder_summary,
        "bookmarks": root_bms + [bm for f in folders for bm in folder_map.get(f["name"], [])],
        "rootBookmarks": root_bms,
        "folderBookmarks": folder_map,
    }


def create_folder(name: str, base_dir: Optional[Path] = None) -> Dict[str, Any]:
    clean = _clean_text(name, 48)
    if not clean:
        return {"ok": False, "errorCode": "empty_folder_name", "error": "Folder name is required"}
    folders = _load_folders_raw(base_dir)
    for f in folders:
        if f["name"].lower() == clean.lower():
            res = get_bookmarks_tree(base_dir)
            res["folder"] = f
            res["alreadyExists"] = True
            return res
    entry = {
        "id": "fld_" + secrets.token_hex(5),
        "name": clean,
        "updatedAt": int(time.time()),
    }
    folders.append(entry)
    _save_folders_raw(folders, base_dir)
    res = get_bookmarks_tree(base_dir)
    res["folder"] = entry
    return res


def delete_folder(folder_key: str, base_dir: Optional[Path] = None) -> Dict[str, Any]:
    """Delete a folder by id or name; moves any bookmarks inside it back to standalone root."""
    key = _clean_text(folder_key, 64)
    if not key:
        return {"ok": False, "error": "Folder key required"}
    folders = _load_folders_raw(base_dir)
    removed_name = ""
    kept: List[Dict[str, Any]] = []
    for f in folders:
        if f["id"] == key or f["name"].lower() == key.lower():
            removed_name = f["name"]
        else:
            kept.append(f)
    if removed_name:
        _save_folders_raw(kept, base_dir)
        bms = _load_bookmarks_raw(base_dir)
        now = int(time.time())
        changed = False
        for bm in bms:
            if not bm.get("deleted") and _clean_text(bm.get("folder"), 48).lower() == removed_name.lower():
                bm["folder"] = ""
                bm["updatedAt"] = now
                changed = True
        if changed:
            _write_json(_bookmarks_path(base_dir), bms, mode=0o600)
    return get_bookmarks_tree(base_dir)


def add_bookmark(
    title: str,
    url: str,
    folder: str = "",
    base_dir: Optional[Path] = None,
) -> Dict[str, Any]:
    clean_url = _clean_url(url)
    if not clean_url:
        return {"ok": False, "errorCode": "empty_url", "error": "URL is required"}
    clean_title = _clean_text(title, 80) or clean_url

    folders = _load_folders_raw(base_dir)
    raw_folder = _clean_text(folder, 48)
    canonical_folder = ""
    if raw_folder:
        canonical_folder = _match_folder_name(raw_folder, folders)
        if not canonical_folder:
            # Auto-create explicit folder if caller passed a new folder name
            folders.append({
                "id": "fld_" + secrets.token_hex(5),
                "name": raw_folder,
                "updatedAt": int(time.time()),
            })
            _save_folders_raw(folders, base_dir)
            canonical_folder = raw_folder

    bms = _load_bookmarks_raw(base_dir)
    now = int(time.time())
    saved_entry: Optional[Dict[str, Any]] = None
    for bm in bms:
        if str(bm.get("url") or "").strip() == clean_url:
            bm["title"] = clean_title
            bm["folder"] = canonical_folder
            bm["deleted"] = False
            bm["updatedAt"] = now
            saved_entry = bm
            break
    if saved_entry is None:
        saved_entry = {
            "id": "bm_" + secrets.token_hex(6),
            "title": clean_title,
            "url": clean_url,
            "folder": canonical_folder,
            "updatedAt": now,
        }
        bms.insert(0, saved_entry)
    _write_json(_bookmarks_path(base_dir), bms, mode=0o600)
    res = get_bookmarks_tree(base_dir)
    res["bookmark"] = saved_entry
    return res


def move_bookmark(bm_id: str, folder: str = "", base_dir: Optional[Path] = None) -> Dict[str, Any]:
    clean_id = str(bm_id or "").strip()
    if not clean_id:
        return {"ok": False, "error": "Bookmark id required"}
    folders = _load_folders_raw(base_dir)
    canonical_folder = _match_folder_name(folder, folders) if folder else ""
    bms = _load_bookmarks_raw(base_dir)
    now = int(time.time())
    found = False
    for bm in bms:
        if str(bm.get("id") or "") == clean_id and not bm.get("deleted"):
            bm["folder"] = canonical_folder
            bm["updatedAt"] = now
            found = True
            break
    if not found:
        return {"ok": False, "error": "Bookmark not found"}
    _write_json(_bookmarks_path(base_dir), bms, mode=0o600)
    return get_bookmarks_tree(base_dir)


def delete_bookmark(bm_id: str, base_dir: Optional[Path] = None) -> Dict[str, Any]:
    clean_id = str(bm_id or "").strip()
    if not clean_id:
        return {"ok": False, "error": "Bookmark id required"}
    bms = _load_bookmarks_raw(base_dir)
    now = int(time.time())
    for bm in bms:
        if str(bm.get("id") or "") == clean_id:
            bm["deleted"] = True
            bm["updatedAt"] = now
    _write_json(_bookmarks_path(base_dir), bms, mode=0o600)
    return get_bookmarks_tree(base_dir)
