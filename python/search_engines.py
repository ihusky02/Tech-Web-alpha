#!/usr/bin/env python3
# Single source of truth for Tech-Web's search engine catalog, localized descriptions,
# settings.json persistence, and omnibox URL/search query normalization.
"""search_engines.py - Single source of truth for Tech-Web search engine choices.

Provides the ordered catalog (Google listed first as default), settings.json
persistence, and URL/query normalization shared across techweb_backend.py,
techweb-control-bridge.py, techweb_settings_helper.py, and techweb-launch.sh.
"""

from __future__ import annotations

import json
import os
import re
import urllib.parse
from pathlib import Path
from typing import Any, Dict, List, Optional

# === Search Engine Catalog ===
# Defines supported engines (Google, DuckDuckGo, Startpage, Brave, Ecosia, Qwant, Bing) and localized copy.
APP_NAME = "harbour-tech-web"
DEFAULT_SEARCH_ENGINE_ID = "google"

SEARCH_ENGINES: List[Dict[str, Any]] = [
    {
        "id": "google",
        "name": "Google",
        "badge": "G",
        "accent": "#4285f4",
        "homeUrl": "https://www.google.com",
        "searchUrl": "https://www.google.com/search?q={q}",
        "desc": {
            "en": "Fast, comprehensive web search",
            "pl": "Szybkie i najpopularniejsze wyniki wyszukiwania",
            "de": "Schnelle, umfassende Websuche",
            "fr": "Recherche Web rapide et complète",
            "es": "Búsqueda web rápida y completa",
        },
    },
    {
        "id": "duckduckgo",
        "name": "DuckDuckGo",
        "badge": "D",
        "accent": "#de5833",
        "homeUrl": "https://duckduckgo.com",
        "searchUrl": "https://duckduckgo.com/?q={q}",
        "desc": {
            "en": "Privacy-first search with no tracking",
            "pl": "Wyszukiwarka stawiająca na prywatność bez śledzenia",
            "de": "Datenschutzfreundliche Suche ohne Tracking",
            "fr": "Recherche respectueuse de la vie privée sans pistage",
            "es": "Búsqueda privada sin rastreo",
        },
    },
    {
        "id": "startpage",
        "name": "Startpage",
        "badge": "S",
        "accent": "#6573ff",
        "homeUrl": "https://www.startpage.com",
        "searchUrl": "https://www.startpage.com/do/search?query={q}",
        "desc": {
            "en": "Private Google search results without profiling",
            "pl": "Wyniki Google bez śledzenia i profilowania",
            "de": "Private Google-Ergebnisse ohne Profiling",
            "fr": "Résultats Google privés sans profilage",
            "es": "Resultados de Google privados sin perfilado",
        },
    },
    {
        "id": "brave",
        "name": "Brave Search",
        "badge": "B",
        "accent": "#fb542b",
        "homeUrl": "https://search.brave.com",
        "searchUrl": "https://search.brave.com/search?q={q}",
        "desc": {
            "en": "Independent search index focused on privacy",
            "pl": "Niezależny indeks wyszukiwania i wysoka prywatność",
            "de": "Unabhängiger Suchindex mit Fokus auf Datenschutz",
            "fr": "Index indépendant axé sur la confidentialité",
            "es": "Índice independiente centrado en la privacidad",
        },
    },
    {
        "id": "ecosia",
        "name": "Ecosia",
        "badge": "E",
        "accent": "#2ee59d",
        "homeUrl": "https://www.ecosia.org",
        "searchUrl": "https://www.ecosia.org/search?q={q}",
        "desc": {
            "en": "Eco-friendly search that plants trees",
            "pl": "Ekologiczna wyszukiwarka sadząca drzewa",
            "de": "Nachhaltige Suche, die Bäume pflanzt",
            "fr": "Moteur écologique qui plante des arbres",
            "es": "Buscador ecológico que planta árboles",
        },
    },
    {
        "id": "qwant",
        "name": "Qwant",
        "badge": "Q",
        "accent": "#5c97ff",
        "homeUrl": "https://www.qwant.com",
        "searchUrl": "https://www.qwant.com/?q={q}",
        "desc": {
            "en": "European privacy-respecting search engine",
            "pl": "Europejska wyszukiwarka dbająca o prywatność",
            "de": "Europäische Suchmaschine mit Datenschutzfokus",
            "fr": "Moteur de recherche européen respectueux de la vie privée",
            "es": "Buscador europeo respetuoso con la privacidad",
        },
    },
    {
        "id": "bing",
        "name": "Bing",
        "badge": "b",
        "accent": "#008373",
        "homeUrl": "https://www.bing.com",
        "searchUrl": "https://www.bing.com/search?q={q}",
        "desc": {
            "en": "Microsoft web search",
            "pl": "Wyszukiwarka internetowa Microsoft",
            "de": "Websuche von Microsoft",
            "fr": "Moteur de recherche Microsoft",
            "es": "Buscador web de Microsoft",
        },
    },
]

_ENGINE_BY_ID: Dict[str, Dict[str, Any]] = {e["id"]: e for e in SEARCH_ENGINES}
_HTTP_SCHEME_RE = re.compile(r"^https?://", re.IGNORECASE)
_CTRL_RE = re.compile(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")

try:
    import url_guard as _url_guard
except Exception:
    _url_guard = None


# === Settings Persistence Helpers ===
# Reads and atomically writes the active search engine choice in settings.json.
def _data_dir(base_dir: Optional[Path] = None) -> Path:
    if base_dir is not None:
        return Path(base_dir)
    env_override = os.environ.get("TECHWEB_DATA_DIR")
    if env_override:
        return Path(env_override)
    return Path.home() / ".local" / "share" / APP_NAME


def _settings_path(base_dir: Optional[Path] = None) -> Path:
    return _data_dir(base_dir) / "settings.json"


def _read_settings(base_dir: Optional[Path] = None) -> Dict[str, Any]:
    p = _settings_path(base_dir)
    try:
        if p.is_file():
            data = json.loads(p.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
    except Exception:
        pass
    return {}


def _write_settings(data: Dict[str, Any], base_dir: Optional[Path] = None) -> None:
    p = _settings_path(base_dir)
    p.parent.mkdir(parents=True, exist_ok=True)
    tmp = p.with_suffix(p.suffix + ".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")
    try:
        os.chmod(str(tmp), 0o600)
    except OSError:
        pass
    os.replace(str(tmp), str(p))


# === Search Engine Lookup & URL Normalization API ===
# Resolves configured engines, builds query URLs, and classifies omnibox inputs as URLs vs. searches.
def is_valid_engine_id(engine_id: Any) -> bool:
    return str(engine_id or "").strip().lower() in _ENGINE_BY_ID


def get_search_engine(engine_id: Optional[str] = None) -> Dict[str, Any]:
    key = str(engine_id or "").strip().lower()
    if key in _ENGINE_BY_ID:
        return dict(_ENGINE_BY_ID[key])
    return dict(_ENGINE_BY_ID[DEFAULT_SEARCH_ENGINE_ID])


def list_search_engines(lang: str = "en") -> List[Dict[str, Any]]:
    code = str(lang or "en").strip().lower()[:2]
    out: List[Dict[str, Any]] = []
    for e in SEARCH_ENGINES:
        descs = e.get("desc") or {}
        out.append({
            "id": e["id"],
            "name": e["name"],
            "badge": e["badge"],
            "accent": e["accent"],
            "homeUrl": e["homeUrl"],
            "searchUrl": e["searchUrl"],
            "description": descs.get(code) or descs.get("en") or "",
            "desc": dict(descs),
        })
    return out


def get_configured_search_engine(base_dir: Optional[Path] = None, lang: str = "en") -> Dict[str, Any]:
    settings = _read_settings(base_dir)
    raw_id = str(settings.get("searchEngine") or "").strip().lower()
    configured = bool(settings.get("searchEngineConfigured", False)) or (raw_id in _ENGINE_BY_ID)
    engine = get_search_engine(raw_id if raw_id in _ENGINE_BY_ID else DEFAULT_SEARCH_ENGINE_ID)
    return {
        "ok": True,
        "engineId": engine["id"],
        "name": engine["name"],
        "homeUrl": engine["homeUrl"],
        "searchUrl": engine["searchUrl"],
        "configured": configured,
        "engines": list_search_engines(lang),
    }


def set_configured_search_engine(engine_id: str, base_dir: Optional[Path] = None, lang: str = "en") -> Dict[str, Any]:
    clean_id = str(engine_id or "").strip().lower()
    if clean_id not in _ENGINE_BY_ID:
        return {
            "ok": False,
            "errorCode": "invalid_search_engine",
            "error": f"Unknown search engine: {engine_id}",
        }
    settings = _read_settings(base_dir)
    settings["searchEngine"] = clean_id
    settings["searchEngineConfigured"] = True
    _write_settings(settings, base_dir)
    return get_configured_search_engine(base_dir, lang=lang)


def get_home_url(engine_id: Optional[str] = None, base_dir: Optional[Path] = None) -> str:
    if engine_id and is_valid_engine_id(engine_id):
        return str(get_search_engine(engine_id)["homeUrl"])
    return str(get_configured_search_engine(base_dir)["homeUrl"])


def build_search_url(query: str, engine_id: Optional[str] = None, base_dir: Optional[Path] = None) -> str:
    if engine_id and is_valid_engine_id(engine_id):
        eng = get_search_engine(engine_id)
    else:
        eng = get_configured_search_engine(base_dir)
    q_clean = str(query or "").strip()
    if not q_clean:
        return str(eng["homeUrl"])
    return str(eng["searchUrl"]).replace("{q}", urllib.parse.quote_plus(q_clean))


def normalize_url(raw: str, engine_id: Optional[str] = None, base_dir: Optional[Path] = None) -> str:
    s = _CTRL_RE.sub("", str(raw or "")).strip()
    if not s:
        return get_home_url(engine_id=engine_id, base_dir=base_dir)
    if s.lower() == "about:blank":
        return "about:blank"
    # Strict allowlist: only valid http:// or https:// URLs pass directly; dangerous/encoded
    # schemes (javascript://%0a..., file://..., data:...) fall back safely to search queries.
    if _HTTP_SCHEME_RE.match(s):
        if _url_guard is not None:
            safe = _url_guard.sanitize_http_url(s)
            if safe:
                return safe
        else:
            try:
                p = urllib.parse.urlsplit(s)
                if p.scheme.lower() in ("http", "https") and p.hostname:
                    return s
            except ValueError:
                pass
    if ":" not in s and " " not in s and "." in s and "\\" not in s:
        cand = "https://" + s
        if _url_guard is None or _url_guard.is_safe_http_url(cand):
            return cand
    return build_search_url(s, engine_id=engine_id, base_dir=base_dir)
