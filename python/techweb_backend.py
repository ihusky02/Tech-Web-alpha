#!/usr/bin/env python3
# Core PyOtherSide Python 3 backend for Tech-Web on Sailfish OS: hardware/GPU profiling,
# Chromium rootfs bootstrap, WebApps, bookmarks & AES-256-GCM password vault, Google Drive
# E2EE sync, GitHub Releases updater, Widevine L3 DRM, and site permissions management.
"""techweb_backend.py - Core Python 3 backend for Tech-Web (Sailfish OS).

Pure Python 3 standard library + system OpenSSL libcrypto (via ctypes) for
zero-dependency AES-256-GCM encryption that is 100% wire-compatible with the
Chrome MV3 companion extension's Web Crypto API.

Capabilities:
1. Adaptive Hardware, Screen & GPU Profiler (Adreno/Mali/GLES/Vulkan/RAM/DPI)
2. Lightweight Chromium Ozone-Wayland runtime bootstrap & WebApp/PWA launcher
3. Local Bookmarks + AES-256-GCM Encrypted Password Vault + Chrome CSV importer
4. Google Drive appDataFolder E2EE two-way sync (OAuth2 Device Flow)
5. GitHub Releases tag auto-updater (ihusky02/Tech-Web, SHA-256 verified)
"""

from __future__ import annotations

import base64
import csv
import ctypes
import ctypes.util
import datetime
import hashlib
import hmac
import http.server
import io
import json
import lzma
import os
import re
import secrets
import shutil
import subprocess
import tarfile
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

try:
    import url_guard as _url_guard
except Exception:
    _url_guard = None

try:
    import pyotherside  # type: ignore
except ImportError:
    pyotherside = None

try:
    import parental_core  # type: ignore
except ImportError:
    import importlib.util as _ilu
    _pc_path = Path(__file__).resolve().parent / "parental_core.py"
    if _pc_path.is_file():
        _spec = _ilu.spec_from_file_location("parental_core", str(_pc_path))
        parental_core = _ilu.module_from_spec(_spec)  # type: ignore
        assert _spec is not None and _spec.loader is not None
        _spec.loader.exec_module(parental_core)  # type: ignore
    else:
        parental_core = None  # type: ignore

try:
    import search_engines  # type: ignore
except ImportError:
    import importlib.util as _ilu2
    _se_path = Path(__file__).resolve().parent / "search_engines.py"
    if _se_path.is_file():
        _spec2 = _ilu2.spec_from_file_location("search_engines", str(_se_path))
        search_engines = _ilu2.module_from_spec(_spec2)  # type: ignore
        assert _spec2 is not None and _spec2.loader is not None
        _spec2.loader.exec_module(search_engines)  # type: ignore
    else:
        search_engines = None  # type: ignore

try:
    import bookmarks_store  # type: ignore
except ImportError:
    import importlib.util as _ilu3
    _bs_path = Path(__file__).resolve().parent / "bookmarks_store.py"
    if _bs_path.is_file():
        _spec3 = _ilu3.spec_from_file_location("bookmarks_store", str(_bs_path))
        bookmarks_store = _ilu3.module_from_spec(_spec3)  # type: ignore
        assert _spec3 is not None and _spec3.loader is not None
        _spec3.loader.exec_module(bookmarks_store)  # type: ignore
    else:
        bookmarks_store = None  # type: ignore

GITHUB_REPO_STABLE = "ihusky02/Tech-Web"
GITHUB_REPO_ALPHA = "ihusky02/Tech-Web-alpha"
GITHUB_REPO = GITHUB_REPO_STABLE
ALLOWED_DL_PREFIXES = (
    f"https://github.com/{GITHUB_REPO_STABLE}/",
    f"https://github.com/{GITHUB_REPO_ALPHA}/",
    "https://objects.githubusercontent.com/",
    "https://release-assets.githubusercontent.com/",
)

# Immutable Tech Suite package identifier — DO NOT CHANGE across releases
TECH_APP_ID = "tech.web.com.pl"
APP_NAME = "harbour-tech-web"
USER_DATA_DIR = Path.home() / ".local" / "share" / APP_NAME
ENGINE_DIR = USER_DATA_DIR / "engine"
ROOTFS_DIR = ENGINE_DIR / "rootfs"
WIDEVINE_DIR = ENGINE_DIR / "widevine"
WIDEVINE_META_FILE = ENGINE_DIR / "widevine_meta.json"
PROFILES_DIR = USER_DATA_DIR / "profiles"

GOOGLE_CHROME_DEB_BASE = "https://dl.google.com/linux/chrome/deb"
ALLOWED_WIDEVINE_PREFIXES = (
    "https://dl.google.com/linux/chrome/deb/",
)
RUNTIME_DIR = USER_DATA_DIR / "runtime"
SYS_APP_DIR = Path(f"/usr/share/{APP_NAME}")

BOOKMARKS_FILE = USER_DATA_DIR / "bookmarks.json"
VAULT_FILE = USER_DATA_DIR / "vault.enc.json"
WEBAPPS_FILE = USER_DATA_DIR / "webapps.json"
GPU_PROFILE_FILE = USER_DATA_DIR / "gpu_profile.json"
SETTINGS_FILE = USER_DATA_DIR / "settings.json"
SYNC_CONFIG_FILE = USER_DATA_DIR / "sync_config.json"
UPDATE_META_FILE = USER_DATA_DIR / "update_check.json"
UPDATE_CHANNEL_FILE = USER_DATA_DIR / "update_channel"
CRASH_STATE_FILE = USER_DATA_DIR / "gpu_crash_count"
APPS_DESKTOP_DIR = Path.home() / ".local" / "share" / "applications"

GDRIVE_SYNC_FILENAME = "techweb-sync-v1.enc"
PBKDF2_ITERATIONS = 600_000
PBKDF2_MIN_ITERATIONS = 100_000
PBKDF2_MAX_ITERATIONS = 5_000_000

# In-memory unlocked vault state (master password is NEVER written to disk)
_VAULT_LOCK = threading.Lock()
_UNLOCKED_PASSWORD: Optional[str] = None
_UNLOCKED_PASSWORDS: List[Dict[str, Any]] = []
_ENGINE_INSTALLING = False
_WIDEVINE_LOCK = threading.Lock()
_WIDEVINE_INSTALLING = False

DEFAULT_WEBAPPS: List[Dict[str, Any]] = [
    {
        "id": "ytmusic",
        "name": "YouTube Music",
        "url": "https://music.youtube.com",
        "category": "Media",
        "ua": "mobile",
        "pinned": True,
        "badge": "♫",
        "accent": "#ff2d55",
    },
    {
        "id": "youtube",
        "name": "YouTube",
        "url": "https://m.youtube.com",
        "category": "Media",
        "ua": "mobile",
        "pinned": True,
        "badge": "▶",
        "accent": "#ff3b30",
    },
    {
        "id": "github",
        "name": "GitHub",
        "url": "https://github.com",
        "category": "Dev",
        "ua": "mobile",
        "pinned": True,
        "badge": "</>",
        "accent": "#00e5ff",
    },
    {
        "id": "gdrive",
        "name": "Google Drive",
        "url": "https://drive.google.com",
        "category": "Cloud",
        "ua": "desktop",
        "pinned": False,
        "badge": "☁",
        "accent": "#2979ff",
    },
]

DEFAULT_BOOKMARKS: List[Dict[str, Any]] = [
    {
        "id": "bm_ddg",
        "title": "DuckDuckGo",
        "url": "https://duckduckgo.com",
        "folder": "Search",
        "updatedAt": 1700000000,
    },
    {
        "id": "bm_ytm",
        "title": "YouTube Music",
        "url": "https://music.youtube.com",
        "folder": "Media",
        "updatedAt": 1700000001,
    },
    {
        "id": "bm_sfos",
        "title": "Sailfish OS Forum",
        "url": "https://forum.sailfishos.org",
        "folder": "Sailfish",
        "updatedAt": 1700000002,
    },
    {
        "id": "bm_gh",
        "title": "GitHub",
        "url": "https://github.com",
        "folder": "Dev",
        "updatedAt": 1700000003,
    },
]


# === Core Utilities, Versioning & Runtime Discovery ===
# Emits PyOtherSide events, performs atomic JSON I/O, detects locale/version/update channels,
# and locates engine launch scripts across runtime overrides and system installations.
def _emit(event: str, payload: Dict[str, Any]) -> None:
    if pyotherside is not None:
        try:
            pyotherside.send(event, payload)
        except Exception:
            pass


def _ensure_dirs() -> None:
    USER_DATA_DIR.mkdir(parents=True, exist_ok=True)
    ENGINE_DIR.mkdir(parents=True, exist_ok=True)
    PROFILES_DIR.mkdir(parents=True, exist_ok=True)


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
    tmp.replace(path)


def get_system_language() -> str:
    for var in ("LC_ALL", "LC_MESSAGES", "LANG", "LANGUAGE"):
        val = (os.environ.get(var) or "").strip()
        if val and val.lower() not in ("c", "posix", "c.utf-8", "c.utf8"):
            code = re.split(r"[_.\-:@]", val)[0].lower()
            if len(code) == 2 and code.isalpha():
                return code
    try:
        lc = Path("/etc/locale.conf")
        if lc.is_file():
            for line in lc.read_text(encoding="utf-8", errors="ignore").splitlines():
                line = line.strip()
                if line.startswith(("LANG=", "LC_MESSAGES=", "LC_ALL=")):
                    raw = line.split("=", 1)[1].strip().strip('"').strip("'")
                    code = re.split(r"[_.\-:@]", raw)[0].lower()
                    if len(code) == 2 and code.isalpha():
                        return code
    except OSError:
        pass
    return "en"


def _read_version_file(p: Path) -> str:
    try:
        if p.is_file():
            return p.read_text(encoding="utf-8", errors="ignore").strip()
    except OSError:
        pass
    return ""


def get_current_version() -> str:
    for p in (
        RUNTIME_DIR / "VERSION",
        SYS_APP_DIR / "VERSION",
        Path(__file__).resolve().parent.parent / "VERSION",
    ):
        v = _read_version_file(p)
        if v:
            return v
    return "0.1.0"


def _parse_ver(v: str) -> Tuple[int, int, int, int, int]:
    s = (v or "").strip().lstrip("vV")
    main_part, _, pre_part = s.partition("-")
    nums = [int(x) for x in re.findall(r"\d+", main_part)[:3]]
    while len(nums) < 3:
        nums.append(0)
    if pre_part:
        pre_nums = [int(x) for x in re.findall(r"\d+", pre_part)]
        return (nums[0], nums[1], nums[2], 0, pre_nums[0] if pre_nums else 0)
    return (nums[0], nums[1], nums[2], 1, 0)


def _evaluate_update(cur: str, tag: str, channel: str) -> Tuple[bool, bool]:
    """Return (has_update, is_channel_switch) supporting both upgrades and Stable<->Alpha switching."""
    if not tag:
        return False, False
    cur_clean = (cur or "").strip().lstrip("vV")
    tag_clean = tag.strip().lstrip("vV")
    cur_is_alpha = "-alpha" in cur_clean.lower()
    target_is_alpha = (str(channel or "").strip().lower() == "alpha")
    channel_switch = (cur_is_alpha != target_is_alpha) and (tag_clean != cur_clean)
    has_upd = (_parse_ver(tag_clean) > _parse_ver(cur_clean)) or channel_switch
    return has_upd, channel_switch


def get_update_channel() -> Dict[str, str]:
    ch = "alpha" if "-alpha" in get_current_version().lower() else "stable"
    try:
        if UPDATE_CHANNEL_FILE.is_file():
            raw = UPDATE_CHANNEL_FILE.read_text(encoding="utf-8", errors="ignore").strip().lower()
            if raw in ("stable", "alpha"):
                ch = raw
    except OSError:
        pass
    repo = GITHUB_REPO_ALPHA if ch == "alpha" else GITHUB_REPO_STABLE
    return {"channel": ch, "repo": repo}


def consume_start_page() -> str:
    """Return requested initial page ('updates', 'vault', 'import_export', or '') and clear one-shot flag."""
    env_page = (os.environ.get("TECHWEB_START_PAGE") or "").strip().lower()
    flag_file = USER_DATA_DIR / ".start_page"
    file_page = ""
    try:
        if flag_file.is_file():
            file_page = flag_file.read_text(encoding="utf-8", errors="ignore").strip().lower()
            flag_file.unlink()
    except OSError:
        pass
    chosen = file_page or env_page
    return chosen if chosen in ("updates", "vault", "import_export") else ""


def get_engine_log_tail(max_lines: int = 35) -> str:
    """Return last lines of engine_last.log for in-app crash diagnostics (tail-read only)."""
    log_path = USER_DATA_DIR / "engine_last.log"
    try:
        if not log_path.is_file():
            return ""
        size = log_path.stat().st_size
        read_bytes = min(size, 65536)
        with log_path.open("rb") as fh:
            if size > read_bytes:
                fh.seek(size - read_bytes)
            chunk = fh.read(read_bytes).decode("utf-8", errors="replace")
        lines = chunk.splitlines()
        return "\n".join(lines[-max(5, int(max_lines)):])
    except OSError:
        return ""


def restart_browser_after_update() -> Dict[str, Any]:
    """Stop any running Tech-Web browser instance and launch the newly updated runtime."""
    pid_file = USER_DATA_DIR / "run-default.pids"
    try:
        if pid_file.is_file():
            for line in pid_file.read_text(encoding="utf-8", errors="ignore").splitlines():
                line = line.strip()
                if line.isdigit():
                    try:
                        os.kill(int(line), 15)
                    except OSError:
                        pass
            time.sleep(0.5)
    except OSError:
        pass
    return launch_url("", "", "Tech-Web", "")


def set_update_channel(channel: str) -> Dict[str, str]:
    ch = "alpha" if str(channel or "").strip().lower() == "alpha" else "stable"
    USER_DATA_DIR.mkdir(parents=True, exist_ok=True)
    UPDATE_CHANNEL_FILE.write_text(ch + "\n", encoding="utf-8")
    try:
        if UPDATE_META_FILE.is_file():
            UPDATE_META_FILE.unlink()
    except OSError:
        pass
    return get_update_channel()


def _find_engine_script(filename: str) -> Optional[Path]:
    for base in (
        RUNTIME_DIR / "engine",
        SYS_APP_DIR / "engine",
        Path(__file__).resolve().parent.parent / "engine",
    ):
        cand = base / filename
        if cand.is_file():
            return cand
    return None


# === OpenSSL libcrypto AES-256-GCM Envelope Encryption ===
# Implements PBKDF2-HMAC-SHA256 key derivation and AES-256-GCM encrypt/decrypt via ctypes
# libcrypto, wire-compatible with the Chrome MV3 companion extension's Web Crypto API.
_LIBCRYPTO: Optional[ctypes.CDLL] = None


def _load_libcrypto() -> ctypes.CDLL:
    global _LIBCRYPTO
    if _LIBCRYPTO is not None:
        return _LIBCRYPTO
    candidates = [
        "libcrypto.so.1.1",
        "libcrypto.so.3",
        "libcrypto.so",
        "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
        "/usr/local/opt/openssl@3/lib/libcrypto.3.dylib",
        "/usr/lib/libcrypto.46.dylib",
        "/usr/lib/libcrypto.44.dylib",
        "/usr/lib/libcrypto.35.dylib",
    ]
    if os.uname().sysname != "Darwin":
        found = ctypes.util.find_library("crypto")
        if found:
            candidates.append(found)
    last_err: Optional[Exception] = None
    for name in candidates:
        try:
            lib = ctypes.CDLL(name)
            lib.EVP_CIPHER_CTX_new.restype = ctypes.c_void_p
            lib.EVP_CIPHER_CTX_free.argtypes = [ctypes.c_void_p]
            lib.EVP_aes_256_gcm.restype = ctypes.c_void_p
            lib.EVP_EncryptInit_ex.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
            lib.EVP_EncryptInit_ex.restype = ctypes.c_int
            lib.EVP_EncryptUpdate.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.c_void_p, ctypes.c_int]
            lib.EVP_EncryptUpdate.restype = ctypes.c_int
            lib.EVP_EncryptFinal_ex.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int)]
            lib.EVP_EncryptFinal_ex.restype = ctypes.c_int
            lib.EVP_DecryptInit_ex.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
            lib.EVP_DecryptInit_ex.restype = ctypes.c_int
            lib.EVP_DecryptUpdate.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int), ctypes.c_void_p, ctypes.c_int]
            lib.EVP_DecryptUpdate.restype = ctypes.c_int
            lib.EVP_DecryptFinal_ex.argtypes = [ctypes.c_void_p, ctypes.c_void_p, ctypes.POINTER(ctypes.c_int)]
            lib.EVP_DecryptFinal_ex.restype = ctypes.c_int
            lib.EVP_CIPHER_CTX_ctrl.argtypes = [ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_void_p]
            lib.EVP_CIPHER_CTX_ctrl.restype = ctypes.c_int
            _LIBCRYPTO = lib
            return lib
        except Exception as exc:
            last_err = exc
    raise RuntimeError(f"OpenSSL libcrypto unavailable: {last_err}")


_EVP_CTRL_GCM_SET_IVLEN = 0x9
_EVP_CTRL_GCM_GET_TAG = 0x10
_EVP_CTRL_GCM_SET_TAG = 0x11


def _derive_key(password: str, salt: bytes, iterations: int = PBKDF2_ITERATIONS) -> bytes:
    return hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations, dklen=32)


def encrypt_envelope(obj: Any, master_password: str) -> Dict[str, Any]:
    """Encrypt JSON-serializable object into a Chrome WebCrypto-compatible AES-256-GCM envelope."""
    lib = _load_libcrypto()
    plaintext = json.dumps(obj, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    salt = secrets.token_bytes(16)
    iv = secrets.token_bytes(12)
    key = _derive_key(master_password, salt, PBKDF2_ITERATIONS)

    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError("EVP_CIPHER_CTX_new failed")
    try:
        if lib.EVP_EncryptInit_ex(ctx, lib.EVP_aes_256_gcm(), None, None, None) != 1:
            raise RuntimeError("EVP_EncryptInit_ex(cipher) failed")
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_SET_IVLEN, len(iv), None) != 1:
            raise RuntimeError("EVP_CTRL_GCM_SET_IVLEN failed")
        if lib.EVP_EncryptInit_ex(ctx, None, None, key, iv) != 1:
            raise RuntimeError("EVP_EncryptInit_ex(key/iv) failed")

        out_buf = ctypes.create_string_buffer(len(plaintext) + 32)
        out_len = ctypes.c_int(0)
        if plaintext:
            if lib.EVP_EncryptUpdate(ctx, out_buf, ctypes.byref(out_len), plaintext, len(plaintext)) != 1:
                raise RuntimeError("EVP_EncryptUpdate failed")
        ct_main = out_buf.raw[: out_len.value]

        fin_buf = ctypes.create_string_buffer(32)
        fin_len = ctypes.c_int(0)
        if lib.EVP_EncryptFinal_ex(ctx, fin_buf, ctypes.byref(fin_len)) != 1:
            raise RuntimeError("EVP_EncryptFinal_ex failed")
        ct_all = ct_main + fin_buf.raw[: fin_len.value]

        tag_buf = ctypes.create_string_buffer(16)
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_GET_TAG, 16, tag_buf) != 1:
            raise RuntimeError("EVP_CTRL_GCM_GET_TAG failed")
        tag = tag_buf.raw[:16]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)

    return {
        "v": 1,
        "alg": "PBKDF2-SHA256+AES-256-GCM",
        "iter": PBKDF2_ITERATIONS,
        "salt": base64.b64encode(salt).decode("ascii"),
        "iv": base64.b64encode(iv).decode("ascii"),
        "ct": base64.b64encode(ct_all).decode("ascii"),
        "tag": base64.b64encode(tag).decode("ascii"),
    }


def decrypt_envelope(env: Dict[str, Any], master_password: str) -> Any:
    """Decrypt AES-256-GCM envelope produced by Tech-Web Python OR Chrome MV3 Web Crypto."""
    lib = _load_libcrypto()
    if not isinstance(env, dict) or env.get("v") != 1:
        raise ValueError("Unsupported encrypted envelope version")
    iterations = int(env.get("iter") or PBKDF2_ITERATIONS)
    if iterations < PBKDF2_MIN_ITERATIONS or iterations > PBKDF2_MAX_ITERATIONS:
        raise ValueError(f"Unsupported PBKDF2 iteration count: {iterations}")
    salt = base64.b64decode(env["salt"])
    iv = base64.b64decode(env["iv"])
    ct = base64.b64decode(env["ct"])
    tag = base64.b64decode(env["tag"])
    if len(tag) != 16:
        raise ValueError("Invalid GCM authentication tag length")

    key = _derive_key(master_password, salt, iterations)
    ctx = lib.EVP_CIPHER_CTX_new()
    if not ctx:
        raise RuntimeError("EVP_CIPHER_CTX_new failed")
    try:
        if lib.EVP_DecryptInit_ex(ctx, lib.EVP_aes_256_gcm(), None, None, None) != 1:
            raise RuntimeError("EVP_DecryptInit_ex(cipher) failed")
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_SET_IVLEN, len(iv), None) != 1:
            raise RuntimeError("EVP_CTRL_GCM_SET_IVLEN failed")
        if lib.EVP_DecryptInit_ex(ctx, None, None, key, iv) != 1:
            raise RuntimeError("EVP_DecryptInit_ex(key/iv) failed")

        out_buf = ctypes.create_string_buffer(len(ct) + 32)
        out_len = ctypes.c_int(0)
        if ct:
            if lib.EVP_DecryptUpdate(ctx, out_buf, ctypes.byref(out_len), ct, len(ct)) != 1:
                raise RuntimeError("EVP_DecryptUpdate failed")
        pt_main = out_buf.raw[: out_len.value]

        tag_buf = ctypes.create_string_buffer(tag, 16)
        if lib.EVP_CIPHER_CTX_ctrl(ctx, _EVP_CTRL_GCM_SET_TAG, 16, tag_buf) != 1:
            raise RuntimeError("EVP_CTRL_GCM_SET_TAG failed")

        fin_buf = ctypes.create_string_buffer(32)
        fin_len = ctypes.c_int(0)
        if lib.EVP_DecryptFinal_ex(ctx, fin_buf, ctypes.byref(fin_len)) != 1:
            raise ValueError("Wrong master password or corrupted vault")
        plaintext = pt_main + fin_buf.raw[: fin_len.value]
    finally:
        lib.EVP_CIPHER_CTX_free(ctx)

    return json.loads(plaintext.decode("utf-8"))


# === Adaptive Hardware, Screen & GPU Profiler ===
# Probes RAM, GPU driver/GLES/Vulkan capabilities, and user namespaces to select the optimal
# Chromium rendering mode (accelerated, safe_gles, or software) and DPI scale factor.
def _read_ram_mb() -> Tuple[int, int]:
    total_mb = 4096
    avail_mb = 1500
    try:
        for line in Path("/proc/meminfo").read_text(encoding="utf-8", errors="ignore").splitlines():
            if line.startswith("MemTotal:"):
                total_mb = int(line.split()[1]) // 1024
            elif line.startswith("MemAvailable:"):
                avail_mb = int(line.split()[1]) // 1024
    except OSError:
        pass
    return total_mb, avail_mb


def _detect_gpu_hardware() -> Dict[str, Any]:
    gpu_model = "Unknown GPU"
    driver = "Unknown"
    has_kgsl = Path("/dev/kgsl-3d0").exists()
    has_dri_render = Path("/dev/dri/renderD128").exists()
    has_vulkan = any(Path("/usr/lib64").glob("libvulkan.so*")) if Path("/usr/lib64").is_dir() else False
    has_hybris = any(Path("/usr/lib64").glob("libhybris*")) or Path("/usr/lib64/libEGL.so.1").exists()

    # Qualcomm Adreno sysfs detection
    for p in (
        Path("/sys/class/kgsl/kgsl-3d0/gpu_model"),
        Path("/sys/devices/platform/soc/3d00000.qcom,kgsl-3d0/kgsl/kgsl-3d0/gpu_model"),
    ):
        try:
            if p.is_file():
                val = p.read_text(encoding="utf-8", errors="ignore").strip()
                if val:
                    gpu_model = val
                    break
        except OSError:
            pass

    if gpu_model == "Unknown GPU":
        if has_kgsl:
            gpu_model = "Qualcomm Adreno (KGSL)"
        elif has_dri_render:
            gpu_model = "Linux DRM/Mesa GPU"
        else:
            gpu_model = "Software Renderer"

    if has_kgsl and has_dri_render:
        driver = "libhybris Wayland-EGL + DRM renderD128"
    elif has_kgsl:
        driver = "libhybris Wayland-EGL (KGSL)"
    elif has_dri_render:
        driver = "Mesa EGL/GLES (DRM)"
    elif has_hybris:
        driver = "libhybris EGL"
    else:
        driver = "SwiftShader CPU"

    return {
        "gpuModel": gpu_model,
        "driver": driver,
        "hasKgsl": has_kgsl,
        "hasDriRender": has_dri_render,
        "hasVulkan": has_vulkan,
        "hasHybris": has_hybris,
    }


def _detect_userns() -> bool:
    try:
        res = subprocess.run(
            ["unshare", "-U", "-r", "true"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=3,
        )
        return res.returncode == 0
    except Exception:
        return False


def probe_hardware_profile(screen_w: int = 1080, screen_h: int = 2340, pixel_ratio: float = 2.5) -> Dict[str, Any]:
    """Inspect device GPU, drivers, RAM, screen geometry & recommend optimal Chromium profile."""
    _ensure_dirs()
    settings = _read_json(SETTINGS_FILE, {})
    gpu_info = _detect_gpu_hardware()
    total_mb, avail_mb = _read_ram_mb()

    crash_count = 0
    try:
        if CRASH_STATE_FILE.is_file():
            crash_count = int(CRASH_STATE_FILE.read_text(encoding="utf-8").strip() or "0")
    except Exception:
        crash_count = 0

    # Recommended rendering mode based on GPU driver compatibility & crash telemetry:
    # On Sailfish OS libhybris (Qualcomm KGSL / msm_drm), Debian Mesa lacks a native
    # msm_drm_dri.so driver so Chromium's GPU rasterizer fails StagingBuffer allocation;
    # Qt 5.15 compositor still uses Adreno hardware OpenGL ES 3.2 while Chromium's
    # multi-threaded software Skia rasterizer gives smooth, glitch-free scrolling.
    if gpu_info["hasDriRender"] and not gpu_info["hasKgsl"] and total_mb >= 3500 and crash_count == 0:
        recommended = "safe_gles"
    else:
        recommended = "software"

    pref_mode = str(settings.get("gpuMode") or "auto")
    if pref_mode == "auto":
        effective = recommended
        if crash_count >= 2:
            effective = "software"
    else:
        effective = pref_mode

    # Compute responsive mobile scale factor from physical screen width (~408 CSS px on phones)
    sw = max(360, int(screen_w or 1080))
    sh = max(640, int(screen_h or 2340))
    pr = float(pixel_ratio or 2.5)
    if sw < 1600:
        auto_scale = round(max(1.5, min(3.5, sw / 408.0)), 2)
    else:
        auto_scale = round(max(1.25, min(3.0, pr)), 2)
    scale_override = settings.get("scaleOverride")
    scale_factor = float(scale_override) if scale_override else auto_scale

    ram_tier = "low" if total_mb < 3500 else ("balanced" if total_mb < 6000 else "high")
    has_qt5_compositor = Path("/opt/qt5/bin/qmlscene").is_file()

    profile = {
        "ok": True,
        "arch": os.uname().machine,
        "gpuModel": gpu_info["gpuModel"],
        "driver": gpu_info["driver"],
        "hasKgsl": gpu_info["hasKgsl"],
        "hasDriRender": gpu_info["hasDriRender"],
        "hasVulkan": gpu_info["hasVulkan"],
        "hasUserNs": _detect_userns(),
        "hasQt5Compositor": has_qt5_compositor,
        "ramTotalMb": total_mb,
        "ramAvailMb": avail_mb,
        "ramTier": ram_tier,
        "screenWidth": sw,
        "screenHeight": sh,
        "pixelRatio": round(pr, 2),
        "autoScaleFactor": auto_scale,
        "scaleFactor": round(scale_factor, 2),
        "preferredMode": pref_mode,
        "recommendedMode": recommended,
        "effectiveMode": effective,
        "crashFallbackCount": crash_count,
        "defaultUa": str(settings.get("defaultUa") or "mobile"),
    }
    _write_json(GPU_PROFILE_FILE, profile, mode=0o644)
    return profile


def save_graphics_settings(gpu_mode: str, scale_override: float = 0.0, default_ua: str = "mobile") -> Dict[str, Any]:
    _ensure_dirs()
    settings = _read_json(SETTINGS_FILE, {})
    if gpu_mode in ("auto", "accelerated", "safe_gles", "software"):
        settings["gpuMode"] = gpu_mode
    if scale_override and 1.0 <= float(scale_override) <= 3.5:
        settings["scaleOverride"] = round(float(scale_override), 2)
    else:
        settings.pop("scaleOverride", None)
    if default_ua in ("mobile", "desktop"):
        settings["defaultUa"] = default_ua
    _write_json(SETTINGS_FILE, settings, mode=0o644)
    if CRASH_STATE_FILE.is_file():
        try:
            CRASH_STATE_FILE.unlink()
        except OSError:
            pass
    cur = _read_json(GPU_PROFILE_FILE, {})
    return probe_hardware_profile(
        int(cur.get("screenWidth") or 1080),
        int(cur.get("screenHeight") or 2340),
        float(cur.get("pixelRatio") or 2.5),
    )


# === Chromium Engine Bootstrap & Browser Launcher ===
# Reports rootfs status, runs techweb-engine-bootstrap.sh with live progress, exports bookmarks
# to Chromium, manages search engines, and launches browser/WebApp sessions.
def get_engine_status() -> Dict[str, Any]:
    _ensure_dirs()
    chromium_bin = ROOTFS_DIR / "usr" / "bin" / "chromium"
    installed = chromium_bin.is_file() and os.access(str(chromium_bin), os.X_OK)
    version = ""
    ver_file = ENGINE_DIR / "ENGINE_VERSION"
    if ver_file.is_file():
        version = ver_file.read_text(encoding="utf-8", errors="ignore").strip()
    suite = ""
    suite_file = ENGINE_DIR / "ENGINE_SUITE"
    if suite_file.is_file():
        suite = suite_file.read_text(encoding="utf-8", errors="ignore").strip()
    if not suite and installed:
        os_rel = ROOTFS_DIR / "etc" / "os-release"
        if os_rel.is_file():
            try:
                for line in os_rel.read_text(encoding="utf-8", errors="ignore").splitlines():
                    if line.startswith("VERSION_CODENAME="):
                        suite = line.split("=", 1)[1].strip().strip('"').strip("'")
                        break
            except OSError:
                pass
    pkg_version = ""
    pkg_file = ENGINE_DIR / "ENGINE_PKG_VERSION"
    if pkg_file.is_file():
        pkg_version = pkg_file.read_text(encoding="utf-8", errors="ignore").strip()
    updated_at = ""
    upd_file = ENGINE_DIR / "ENGINE_UPDATED_AT"
    if upd_file.is_file():
        updated_at = upd_file.read_text(encoding="utf-8", errors="ignore").strip()
    size_mb = 0
    if installed:
        try:
            proc = subprocess.run(
                ["du", "-sm", str(ROOTFS_DIR)],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=5,
            )
            if proc.stdout.strip():
                size_mb = int(proc.stdout.split()[0])
        except Exception:
            size_mb = 0
    target_suite = "trixie"
    needs_migration = bool(installed and suite and suite != target_suite)
    return {
        "installed": installed,
        "installing": _ENGINE_INSTALLING,
        "version": version,
        "pkgVersion": pkg_version,
        "suite": suite,
        "targetSuite": target_suite,
        "needsSuiteMigration": needs_migration,
        "updatedAt": updated_at,
        "sizeMb": size_mb,
        "hasQt5Compositor": Path("/opt/qt5/bin/qmlscene").is_file(),
        "rootfsPath": str(ROOTFS_DIR),
    }


def check_engine_update() -> Dict[str, Any]:
    """Check Debian security repo inside rootfs for a newer Chromium package or suite migration."""
    st = get_engine_status()
    if not st["installed"]:
        return {"ok": False, "error": "Chromium engine is not installed"}
    script = _find_engine_script("techweb-engine-update.sh")
    if not script:
        return {"ok": False, "error": "Engine update script not found"}

    def _worker() -> None:
        try:
            proc = subprocess.run(
                ["sh", str(script), "--check"],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                timeout=90,
            )
            kv: Dict[str, str] = {}
            for line in (proc.stdout or "").splitlines():
                if "=" in line and not line.startswith("STAGE:"):
                    k, v = line.split("=", 1)
                    kv[k.strip()] = v.strip()
            if proc.returncode == 0:
                _emit("engineUpdateCheckFinished", {
                    "ok": True,
                    "installedPkg": kv.get("INSTALLED_PKG", ""),
                    "candidatePkg": kv.get("CANDIDATE_PKG", ""),
                    "updateAvailable": kv.get("UPDATE_AVAILABLE", "false") == "true",
                    "suite": kv.get("SUITE", st.get("suite", "")),
                    "targetSuite": kv.get("TARGET_SUITE", "trixie"),
                    "needsSuiteMigration": kv.get("NEEDS_MIGRATION", "false") == "true",
                    "error": "",
                })
            else:
                _emit("engineUpdateCheckFinished", {
                    "ok": False,
                    "updateAvailable": False,
                    "suite": st.get("suite", ""),
                    "targetSuite": "trixie",
                    "needsSuiteMigration": bool(st.get("needsSuiteMigration")),
                    "error": (proc.stdout or f"Exit code {proc.returncode}").strip()[-240:],
                })
        except Exception as exc:
            _emit("engineUpdateCheckFinished", {
                "ok": False,
                "updateAvailable": False,
                "suite": st.get("suite", ""),
                "targetSuite": "trixie",
                "needsSuiteMigration": bool(st.get("needsSuiteMigration")),
                "error": str(exc),
            })

    threading.Thread(target=_worker, daemon=True).start()
    return {"ok": True}


def update_engine(migrate_suite: bool = False) -> Dict[str, Any]:
    """Upgrade Chromium security packages in-place, or rebuild rootfs on Debian 13 trixie (preserving profiles)."""
    if migrate_suite:
        return install_engine(force=True)
    global _ENGINE_INSTALLING
    if _ENGINE_INSTALLING:
        return {"ok": False, "error": "Engine update already running"}
    script = _find_engine_script("techweb-engine-update.sh")
    if not script:
        return {"ok": False, "error": "Engine update script not found"}
    _ENGINE_INSTALLING = True

    def _worker() -> None:
        global _ENGINE_INSTALLING
        try:
            proc = subprocess.Popen(
                ["sh", str(script)],
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
            last_lines: List[str] = []
            assert proc.stdout is not None
            for raw in proc.stdout:
                line = raw.strip()
                if not line:
                    continue
                last_lines.append(line)
                if len(last_lines) > 20:
                    last_lines.pop(0)
                if line.startswith("STAGE:"):
                    parts = line.split(":", 2)
                    stage_key = parts[1] if len(parts) > 1 else "working"
                    msg = parts[2] if len(parts) > 2 else line
                    _emit("engineInstallProgress", {"stage": stage_key, "message": msg})
            rc = proc.wait()
            st = get_engine_status()
            if rc == 0 and st["installed"]:
                _emit("engineInstallFinished", {
                    "ok": True,
                    "version": st["version"],
                    "pkgVersion": st["pkgVersion"],
                    "suite": st["suite"],
                    "sizeMb": st["sizeMb"],
                })
            else:
                err_tail = " | ".join(last_lines[-3:]) if last_lines else f"Exit code {rc}"
                _emit("engineInstallFinished", {"ok": False, "error": err_tail})
        except Exception as exc:
            _emit("engineInstallFinished", {"ok": False, "error": str(exc)})
        finally:
            _ENGINE_INSTALLING = False

    threading.Thread(target=_worker, daemon=True).start()
    return {"ok": True}


def install_engine(force: bool = False) -> Dict[str, Any]:
    global _ENGINE_INSTALLING
    if _ENGINE_INSTALLING:
        return {"ok": False, "error": "Engine installation already running"}
    script = _find_engine_script("techweb-engine-bootstrap.sh")
    if not script:
        return {"ok": False, "error": "Bootstrap script not found"}
    _ENGINE_INSTALLING = True

    def _worker() -> None:
        global _ENGINE_INSTALLING
        try:
            cmd = ["sh", str(script)]
            if force:
                cmd.append("--force")
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                bufsize=1,
            )
            last_lines: List[str] = []
            assert proc.stdout is not None
            for raw in proc.stdout:
                line = raw.strip()
                if not line:
                    continue
                last_lines.append(line)
                if len(last_lines) > 20:
                    last_lines.pop(0)
                if line.startswith("STAGE:"):
                    parts = line.split(":", 2)
                    stage_key = parts[1] if len(parts) > 1 else "working"
                    msg = parts[2] if len(parts) > 2 else line
                    _emit("engineInstallProgress", {"stage": stage_key, "message": msg})
            rc = proc.wait()
            st = get_engine_status()
            if rc == 0 and st["installed"]:
                _emit("engineInstallFinished", {"ok": True, "version": st["version"], "sizeMb": st["sizeMb"]})
            else:
                err_tail = " | ".join(last_lines[-3:]) if last_lines else f"Exit code {rc}"
                _emit("engineInstallFinished", {"ok": False, "error": err_tail})
        except Exception as exc:
            _emit("engineInstallFinished", {"ok": False, "error": str(exc)})
        finally:
            _ENGINE_INSTALLING = False

    threading.Thread(target=_worker, daemon=True).start()
    return {"ok": True}


def _export_bookmarks_to_chromium(profile_slug: str = "default") -> None:
    """Sync Tech-Web bookmarks into Chromium's native Default/Bookmarks JSON file."""
    if profile_slug == "child" and parental_core is not None:
        bms = parental_core.ensure_child_bookmarks()
    else:
        bms = list_bookmarks()
    children = []
    now_us = str(int((time.time() + 11644473600) * 1_000_000))
    for idx, bm in enumerate(bms, start=10):
        children.append({
            "date_added": now_us,
            "guid": f"00000000-0000-4000-8000-{idx:012d}",
            "id": str(idx),
            "name": str(bm.get("title") or bm.get("url") or "Bookmark"),
            "type": "url",
            "url": str(bm.get("url") or (search_engines.get_home_url() if search_engines is not None else "https://www.google.com")),
        })
    chrome_bm = {
        "checksum": "",
        "roots": {
            "bookmark_bar": {
                "children": children,
                "date_added": now_us,
                "date_modified": now_us,
                "guid": "0bc5d13f-2cba-5d74-951f-3f233fe6c908",
                "id": "1",
                "name": "Tech-Web Bookmarks",
                "type": "folder",
            },
            "other": {"children": [], "date_added": now_us, "date_modified": "0", "id": "2", "name": "Other", "type": "folder"},
            "synced": {"children": [], "date_added": now_us, "date_modified": "0", "id": "3", "name": "Mobile", "type": "folder"},
        },
        "version": 1,
    }
    safe_prof = "child" if profile_slug == "child" else "default"
    dst = PROFILES_DIR / safe_prof / "Default" / "Bookmarks"
    try:
        _write_json(dst, chrome_bm, mode=0o600)
    except Exception:
        pass


def normalize_url(raw: str) -> str:
    if search_engines is not None:
        return search_engines.normalize_url(raw)
    s = re.sub(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+", "", str(raw or "")).strip()
    if not s:
        return "https://www.google.com"
    if s.lower() == "about:blank":
        return "about:blank"
    try:
        p = urllib.parse.urlsplit(s)
        if p.scheme.lower() in ("http", "https") and p.hostname and not any(c in p.netloc for c in (" ", "\\")):
            return s
    except ValueError:
        pass
    if ":" not in s and " " not in s and "." in s and "\\" not in s:
        return "https://" + s
    return "https://www.google.com/search?q=" + urllib.parse.quote_plus(s)


def get_search_engine_status() -> Dict[str, Any]:
    lang = get_system_language()
    if search_engines is not None:
        return search_engines.get_configured_search_engine(lang=lang)
    return {
        "ok": True,
        "engineId": "google",
        "name": "Google",
        "homeUrl": "https://www.google.com",
        "searchUrl": "https://www.google.com/search?q={q}",
        "configured": True,
        "engines": [],
    }


def set_search_engine(engine_id: str) -> Dict[str, Any]:
    if search_engines is None:
        return {"ok": False, "error": "search_engines unavailable"}
    if parental_core is not None:
        pst = parental_core.get_status()
        if pst.get("setupCompleted") and pst.get("isChild"):
            return {"ok": False, "errorCode": "guardian_pin_required", "error": "Unlock Guardian Zone in TechApps Settings to change search engine in Child mode."}
    return search_engines.set_configured_search_engine(engine_id, lang=get_system_language())


def launch_url(
    url: str,
    webapp_id: str = "",
    title: str = "Tech-Web",
    ua_mode: str = "",
) -> Dict[str, Any]:
    """Spawn Tech-Web Chromium engine in Browser or isolated WebApp/PWA mode."""
    st = get_engine_status()
    if not st["installed"]:
        return {"ok": False, "errorCode": "engine_not_installed", "error": "Chromium engine is not installed yet."}
    launcher = _find_engine_script("techweb-launch.sh")
    if not launcher:
        return {"ok": False, "errorCode": "launcher_missing", "error": "techweb-launch.sh missing."}

    active_prof = parental_core.get_active_chromium_profile() if parental_core is not None else "default"
    target = normalize_url(url)
    if not webapp_id:
        _export_bookmarks_to_chromium(active_prof)

    settings = _read_json(SETTINGS_FILE, {})
    effective_ua = ua_mode if ua_mode in ("mobile", "desktop") else str(settings.get("defaultUa") or "mobile")

    cmd = [
        "sh",
        str(launcher),
        "--profile", active_prof,
        "--url", target,
        "--title", title or "Tech-Web",
        "--ua", effective_ua,
    ]
    if webapp_id:
        cmd.extend(["--webapp-id", webapp_id])

    try:
        subprocess.Popen(
            cmd,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return {"ok": True, "url": target}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


# === WebApps / PWA Registry & App-Grid Shortcuts ===
# Manages saved WebApp definitions and creates/removes Sailfish OS .desktop launcher shortcuts.
def _safe_id(name: str) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", (name or "app").lower()).strip("-")
    return (slug[:24] or "webapp")


def list_webapps() -> List[Dict[str, Any]]:
    _ensure_dirs()
    apps = _read_json(WEBAPPS_FILE, None)
    if not isinstance(apps, list):
        apps = [dict(a) for a in DEFAULT_WEBAPPS]
        _write_json(WEBAPPS_FILE, apps, mode=0o644)
    for app in apps:
        aid = str(app.get("id") or "")
        app["hasShortcut"] = (APPS_DESKTOP_DIR / f"techweb-app-{aid}.desktop").is_file()
    return apps


def _sanitize_desktop_text(raw: str, max_len: int = 120) -> str:
    return re.sub(r"[\x00-\x1f\x7f]+", " ", str(raw or "")).strip()[:max_len]


def save_webapp(name: str, url: str, ua: str = "mobile", category: str = "WebApp", pinned: bool = True) -> Dict[str, Any]:
    clean_name = _sanitize_desktop_text(name, max_len=80)
    raw_url = str(url or "").strip()
    if _url_guard is not None:
        if _url_guard.is_dangerous_or_internal_url(raw_url, allow_about_blank=False):
            return {"ok": False, "error": "WebApp URL must use http:// or https://"}
        raw_clean = _url_guard.strip_control_and_bidi(raw_url)
    else:
        raw_clean = re.sub(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+", "", raw_url).strip()
    if re.match(r"^[a-zA-Z][a-zA-Z0-9+.-]*:", raw_clean) and not re.match(r"^https?://", raw_clean, re.IGNORECASE):
        return {"ok": False, "error": "WebApp URL must use http:// or https://"}
    clean_url = normalize_url(raw_clean)
    if not clean_name:
        return {"ok": False, "error": "WebApp name is required"}
    if not re.match(r"^https?://", clean_url, re.IGNORECASE):
        return {"ok": False, "error": "WebApp URL must use http:// or https://"}
    apps = list_webapps()
    base_id = _safe_id(clean_name)
    existing_ids = {a.get("id") for a in apps}
    aid = base_id
    n = 2
    while aid in existing_ids:
        aid = f"{base_id}-{n}"
        n += 1
    entry = {
        "id": aid,
        "name": clean_name,
        "url": clean_url,
        "category": _sanitize_desktop_text(category or "WebApp", max_len=40) or "WebApp",
        "ua": "desktop" if ua == "desktop" else "mobile",
        "pinned": bool(pinned),
        "badge": clean_name[:2].upper(),
        "accent": "#00e5ff",
    }
    apps.insert(0, entry)
    _write_json(WEBAPPS_FILE, apps, mode=0o600)
    return {"ok": True, "app": entry}


def delete_webapp(webapp_id: str) -> Dict[str, Any]:
    apps = list_webapps()
    new_apps = [a for a in apps if a.get("id") != webapp_id]
    _write_json(WEBAPPS_FILE, new_apps, mode=0o600)
    remove_webapp_shortcut(webapp_id)
    return {"ok": True}


def create_webapp_shortcut(webapp_id: str) -> Dict[str, Any]:
    """Create a Sailfish OS App Grid .desktop launcher for a WebApp using safe slug-only Exec."""
    safe_wid = str(webapp_id or "").strip()
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,47}", safe_wid):
        return {"ok": False, "error": "Invalid WebApp identifier"}
    apps = list_webapps()
    target = next((a for a in apps if a.get("id") == safe_wid), None)
    if not target:
        return {"ok": False, "error": "WebApp not found"}
    launcher = _find_engine_script("techweb-launch.sh")
    if not launcher:
        return {"ok": False, "error": "techweb-launch.sh missing"}
    safe_name = _sanitize_desktop_text(target.get("name") or safe_wid, max_len=80) or safe_wid
    safe_url = _sanitize_desktop_text(target.get("url") or "", max_len=300)
    if not re.match(r"^https?://", safe_url, re.IGNORECASE):
        return {"ok": False, "error": "Refused non-HTTP(S) WebApp URL"}
    APPS_DESKTOP_DIR.mkdir(parents=True, exist_ok=True)
    desktop_path = APPS_DESKTOP_DIR / f"techweb-app-{safe_wid}.desktop"
    content = (
        "[Desktop Entry]\n"
        "Type=Application\n"
        f"Name={safe_name}\n"
        f"Comment=Tech-Web App ({safe_url})\n"
        "Icon=harbour-tech-web\n"
        f"Exec=/bin/sh \"{launcher}\" --webapp-id {safe_wid}\n"
        "Categories=Network;WebBrowser;\n\n"
        "[X-Sailjail]\n"
        "Sandboxing=Disabled\n"
    )
    desktop_path.write_text(content, encoding="utf-8")
    try:
        os.chmod(str(desktop_path), 0o644)
    except OSError:
        pass
    return {"ok": True, "path": str(desktop_path)}


def remove_webapp_shortcut(webapp_id: str) -> Dict[str, Any]:
    desktop_path = APPS_DESKTOP_DIR / f"techweb-app-{webapp_id}.desktop"
    if desktop_path.is_file():
        try:
            desktop_path.unlink()
        except OSError:
            pass
    return {"ok": True}


# === Bookmarks & Parental Profile Helpers ===
# Delegates bookmark tree CRUD to bookmarks_store and forwards profile setup/switch actions to parental_core.
def list_bookmarks() -> List[Dict[str, Any]]:
    _ensure_dirs()
    if parental_core is not None and parental_core.get_active_chromium_profile() == "child":
        return parental_core.ensure_child_bookmarks()
    bms = _read_json(BOOKMARKS_FILE, None)
    if not isinstance(bms, list):
        bms = [dict(b) for b in DEFAULT_BOOKMARKS]
        _write_json(BOOKMARKS_FILE, bms, mode=0o600)
    return [b for b in bms if not b.get("deleted")]


# --- Parental Control & Profile Helpers (settings live in TechApps -> Tech-Web) ---

def get_parental_status() -> Dict[str, Any]:
    if parental_core is None:
        return {"ok": True, "setupCompleted": True, "activeProfile": "adult", "isChild": False, "pinConfigured": False}
    return parental_core.get_status()


def complete_initial_profile_setup(profile: str, pin: str = "", search_engine: str = "") -> Dict[str, Any]:
    if parental_core is None:
        return {"ok": False, "error": "parental_core unavailable"}
    res = parental_core.complete_initial_setup(profile, pin)
    if res.get("ok") and search_engines is not None:
        chosen = str(search_engine or "").strip().lower()
        if not search_engines.is_valid_engine_id(chosen):
            chosen = search_engines.DEFAULT_SEARCH_ENGINE_ID
        se_res = search_engines.set_configured_search_engine(chosen, lang=get_system_language())
        if se_res.get("ok"):
            res["searchEngine"] = se_res["engineId"]
            res["searchEngineName"] = se_res["name"]
            res["searchEngineHomeUrl"] = se_res["homeUrl"]
    return res


def switch_profile_quick(target_profile: str, pin: str = "") -> Dict[str, Any]:
    if parental_core is None:
        return {"ok": False, "error": "parental_core unavailable"}
    return parental_core.switch_profile(target_profile, pin=pin, context="hub_switch")


def open_techapps_settings() -> Dict[str, Any]:
    """Open Sailfish OS Settings -> System -> TechApps (where Tech-Web parental settings live)."""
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
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
            )
            return {"ok": True, "transport": "jolla-settings"}
        return {"ok": False, "error": "Settings app unavailable"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def _load_all_bookmarks_raw() -> List[Dict[str, Any]]:
    _ensure_dirs()
    bms = _read_json(BOOKMARKS_FILE, None)
    if not isinstance(bms, list):
        bms = [dict(b) for b in DEFAULT_BOOKMARKS]
        _write_json(BOOKMARKS_FILE, bms, mode=0o600)
    return bms


def get_bookmarks_tree() -> Dict[str, Any]:
    if bookmarks_store is not None:
        if parental_core is not None and parental_core.get_active_chromium_profile() == "child":
            return bookmarks_store.get_bookmarks_tree(child_bookmarks=parental_core.ensure_child_bookmarks())
        return bookmarks_store.get_bookmarks_tree()
    bms = list_bookmarks()
    return {"ok": True, "readOnly": False, "folders": [], "bookmarks": bms, "rootBookmarks": bms, "folderBookmarks": {}}


def add_bookmark(title: str, url: str, folder: str = "") -> Dict[str, Any]:
    if bookmarks_store is not None:
        return bookmarks_store.add_bookmark(title, url, folder=folder)
    clean_url = normalize_url(url)
    clean_title = (title or "").strip() or clean_url
    bms = _load_all_bookmarks_raw()
    now = int(time.time())
    for bm in bms:
        if bm.get("url") == clean_url:
            bm["title"] = clean_title
            bm["folder"] = (folder or "").strip()
            bm["deleted"] = False
            bm["updatedAt"] = now
            _write_json(BOOKMARKS_FILE, bms, mode=0o600)
            return {"ok": True, "bookmark": bm}
    entry = {
        "id": "bm_" + secrets.token_hex(6),
        "title": clean_title,
        "url": clean_url,
        "folder": (folder or "").strip(),
        "updatedAt": now,
    }
    bms.insert(0, entry)
    _write_json(BOOKMARKS_FILE, bms, mode=0o600)
    return {"ok": True, "bookmark": entry}


def delete_bookmark(bm_id: str) -> Dict[str, Any]:
    if bookmarks_store is not None:
        return bookmarks_store.delete_bookmark(bm_id)
    bms = _load_all_bookmarks_raw()
    now = int(time.time())
    for bm in bms:
        if bm.get("id") == bm_id:
            bm["deleted"] = True
            bm["updatedAt"] = now
    _write_json(BOOKMARKS_FILE, bms, mode=0o600)
    return {"ok": True}


# === Encrypted Password Vault & Chrome CSV Importer ===
# Unlocks/locks the AES-256-GCM password vault in memory, manages credentials, and imports Chrome CSV exports.
def vault_status() -> Dict[str, Any]:
    _ensure_dirs()
    with _VAULT_LOCK:
        return {
            "exists": VAULT_FILE.is_file(),
            "unlocked": _UNLOCKED_PASSWORD is not None,
            "count": len([p for p in _UNLOCKED_PASSWORDS if not p.get("deleted")]) if _UNLOCKED_PASSWORD is not None else 0,
        }


def _persist_vault_locked() -> None:
    assert _UNLOCKED_PASSWORD is not None
    env = encrypt_envelope({"passwords": _UNLOCKED_PASSWORDS, "updatedAt": int(time.time())}, _UNLOCKED_PASSWORD)
    _write_json(VAULT_FILE, env, mode=0o600)


def unlock_vault(master_password: str) -> Dict[str, Any]:
    global _UNLOCKED_PASSWORD, _UNLOCKED_PASSWORDS
    pw = (master_password or "")
    if len(pw) < 4:
        return {"ok": False, "error": "Master password must be at least 4 characters"}
    _ensure_dirs()
    with _VAULT_LOCK:
        if VAULT_FILE.is_file():
            try:
                env = _read_json(VAULT_FILE, {})
                data = decrypt_envelope(env, pw)
                _UNLOCKED_PASSWORD = pw
                _UNLOCKED_PASSWORDS = list(data.get("passwords") or [])
                return {"ok": True, "created": False, "count": len([p for p in _UNLOCKED_PASSWORDS if not p.get("deleted")])}
            except Exception as exc:
                return {"ok": False, "error": str(exc)}
        else:
            _UNLOCKED_PASSWORD = pw
            _UNLOCKED_PASSWORDS = []
            _persist_vault_locked()
            return {"ok": True, "created": True, "count": 0}


def lock_vault() -> Dict[str, Any]:
    global _UNLOCKED_PASSWORD, _UNLOCKED_PASSWORDS
    with _VAULT_LOCK:
        _UNLOCKED_PASSWORD = None
        _UNLOCKED_PASSWORDS = []
    return {"ok": True}


def list_passwords(query: str = "") -> Dict[str, Any]:
    with _VAULT_LOCK:
        if _UNLOCKED_PASSWORD is None:
            return {"ok": False, "locked": True, "items": []}
        q = (query or "").strip().lower()
        items = []
        for p in _UNLOCKED_PASSWORDS:
            if p.get("deleted"):
                continue
            if q and q not in (p.get("name", "").lower() + " " + p.get("url", "").lower() + " " + p.get("username", "").lower()):
                continue
            items.append(dict(p))
        items.sort(key=lambda x: (x.get("name") or x.get("url") or "").lower())
        return {"ok": True, "locked": False, "items": items}


def add_password(name: str, url: str, username: str, password: str, note: str = "") -> Dict[str, Any]:
    with _VAULT_LOCK:
        if _UNLOCKED_PASSWORD is None:
            return {"ok": False, "error": "Vault is locked"}
        clean_url = normalize_url(url) if (url or "").strip() else ""
        clean_name = (name or "").strip() or clean_url or "Login"
        entry = {
            "id": "pw_" + secrets.token_hex(6),
            "name": clean_name,
            "url": clean_url,
            "username": (username or "").strip(),
            "password": password or "",
            "note": (note or "").strip(),
            "updatedAt": int(time.time()),
        }
        _UNLOCKED_PASSWORDS.append(entry)
        _persist_vault_locked()
        return {"ok": True, "entry": entry}


def delete_password(pw_id: str) -> Dict[str, Any]:
    with _VAULT_LOCK:
        if _UNLOCKED_PASSWORD is None:
            return {"ok": False, "error": "Vault is locked"}
        now = int(time.time())
        for p in _UNLOCKED_PASSWORDS:
            if p.get("id") == pw_id:
                p["deleted"] = True
                p["updatedAt"] = now
        _persist_vault_locked()
        return {"ok": True}


def import_chrome_passwords_csv(csv_path_or_content: str, allowed_roots: Optional[List[Path]] = None) -> Dict[str, Any]:
    """Import passwords exported from Google Chrome (CSV columns: name,url,username,password,note)."""
    with _VAULT_LOCK:
        if _UNLOCKED_PASSWORD is None:
            return {"ok": False, "error": "Unlock vault first before importing CSV"}
        raw = (csv_path_or_content or "").strip()
        if raw.startswith("file://"):
            raw = urllib.parse.unquote(raw[7:])
        text = ""
        if raw and "\n" not in raw:
            cand = Path(raw).expanduser()
            if cand.exists():
                try:
                    resolved = cand.resolve()
                except OSError:
                    return {"ok": False, "error": "Invalid CSV path"}
                roots = [
                    Path(r).expanduser().resolve()
                    for r in (allowed_roots if allowed_roots is not None else [
                        Path.home() / "Downloads",
                        Path.home() / "Documents",
                        USER_DATA_DIR,
                    ])
                ]
                if not any(resolved == r or r in resolved.parents for r in roots):
                    return {"ok": False, "error": "CSV path outside allowed directories"}
                if not resolved.is_file():
                    return {"ok": False, "error": "CSV file not found"}
                if resolved.stat().st_size > 10 * 1024 * 1024:
                    return {"ok": False, "error": "CSV file exceeds 10 MB limit"}
                text = resolved.read_text(encoding="utf-8-sig", errors="replace")
            else:
                text = raw
        else:
            if len(raw.encode("utf-8", errors="ignore")) > 10 * 1024 * 1024:
                return {"ok": False, "error": "CSV input exceeds 10 MB limit"}
            text = raw
        if not text:
            return {"ok": False, "error": "Empty CSV input"}

        ctrl_re = re.compile(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")
        reader = csv.DictReader(io.StringIO(text))
        existing_keys = {
            (p.get("url", ""), p.get("username", ""))
            for p in _UNLOCKED_PASSWORDS
            if not p.get("deleted")
        }
        added = 0
        now = int(time.time())
        for row in reader:
            raw_url = ctrl_re.sub("", (row.get("url") or row.get("URL") or "")).strip()
            url = ""
            if raw_url:
                try:
                    pu = urllib.parse.urlsplit(raw_url)
                    if pu.scheme.lower() in ("http", "https") and pu.hostname:
                        url = raw_url[:512]
                except ValueError:
                    url = ""
            user = ctrl_re.sub("", (row.get("username") or row.get("Username") or "")).strip()[:256]
            pw = (row.get("password") or row.get("Password") or "").strip()[:512]
            name = ctrl_re.sub(" ", (row.get("name") or row.get("Name") or url or "Login")).strip()[:160]
            note = ctrl_re.sub(" ", (row.get("note") or row.get("Note") or "")).strip()[:512]
            if not pw and not user:
                continue
            key = (url, user)
            if key in existing_keys:
                continue
            existing_keys.add(key)
            _UNLOCKED_PASSWORDS.append({
                "id": "pw_" + secrets.token_hex(6),
                "name": name,
                "url": url,
                "username": user,
                "password": pw,
                "note": note,
                "updatedAt": now,
            })
            added += 1
        if added > 0:
            _persist_vault_locked()
        return {"ok": True, "imported": added}


def export_passwords_csv(out_dir: Optional[str] = None) -> Dict[str, Any]:
    """Export unlocked vault logins to Chrome-compatible CSV with strict 0600 permissions."""
    with _VAULT_LOCK:
        if _UNLOCKED_PASSWORD is None:
            return {"ok": False, "error": "Unlock vault first before exporting CSV"}
        target_dir = Path(out_dir).expanduser() if out_dir else (Path.home() / "Downloads")
        target_dir.mkdir(parents=True, exist_ok=True)
        stamp = time.strftime("%Y%m%d_%H%M%S", time.localtime())
        out_path = target_dir / f"tech-web-passwords-{stamp}.csv"

        buf = io.StringIO()
        writer = csv.writer(buf)
        writer.writerow(["name", "url", "username", "password", "note"])
        count = 0
        for item in _UNLOCKED_PASSWORDS:
            if item.get("deleted"):
                continue
            writer.writerow([
                str(item.get("name") or ""),
                str(item.get("url") or ""),
                str(item.get("username") or ""),
                str(item.get("password") or ""),
                str(item.get("note") or ""),
            ])
            count += 1

        tmp_path = out_path.with_suffix(".csv.tmp")
        fd = os.open(str(tmp_path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(buf.getvalue())
        os.replace(str(tmp_path), str(out_path))
        os.chmod(str(out_path), 0o600)
        return {"ok": True, "path": str(out_path), "filename": out_path.name, "exported": count}


# === Google Drive E2EE Sync (OAuth2 Device Flow) ===
# Authenticates via OAuth2 Device Flow, refreshes tokens, and performs encrypted two-way merges
# of bookmarks and passwords in Google Drive's private appDataFolder.
def get_sync_status() -> Dict[str, Any]:
    _ensure_dirs()
    cfg = _read_json(SYNC_CONFIG_FILE, {})
    return {
        "configured": bool(cfg.get("clientId")),
        "connected": bool(cfg.get("refreshToken")),
        "clientId": str(cfg.get("clientId") or ""),
        "lastSyncAt": int(cfg.get("lastSyncAt") or 0),
        "lastSyncText": str(cfg.get("lastSyncText") or ""),
    }


def save_sync_config(client_id: str, client_secret: str = "") -> Dict[str, Any]:
    _ensure_dirs()
    cfg = _read_json(SYNC_CONFIG_FILE, {})
    cfg["clientId"] = (client_id or "").strip()
    if client_secret is not None:
        cfg["clientSecret"] = client_secret.strip()
    _write_json(SYNC_CONFIG_FILE, cfg, mode=0o600)
    return get_sync_status()


def disconnect_google_sync() -> Dict[str, Any]:
    cfg = _read_json(SYNC_CONFIG_FILE, {})
    for k in ("accessToken", "refreshToken", "tokenExpiresAt", "deviceCode"):
        cfg.pop(k, None)
    _write_json(SYNC_CONFIG_FILE, cfg, mode=0o600)
    return get_sync_status()


def start_google_device_auth() -> Dict[str, Any]:
    """Start Google OAuth2 Device Code flow for drive.appdata (no redirect URI needed)."""
    cfg = _read_json(SYNC_CONFIG_FILE, {})
    client_id = str(cfg.get("clientId") or "").strip()
    if not client_id:
        return {"ok": False, "error": "Enter your Google OAuth Client ID first"}
    body = urllib.parse.urlencode({
        "client_id": client_id,
        "scope": "https://www.googleapis.com/auth/drive.appdata",
    }).encode("utf-8")
    req = urllib.request.Request(
        "https://oauth2.googleapis.com/device/code",
        data=body,
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        cfg["deviceCode"] = data.get("device_code", "")
        _write_json(SYNC_CONFIG_FILE, cfg, mode=0o600)
        return {
            "ok": True,
            "userCode": data.get("user_code", ""),
            "verificationUrl": data.get("verification_url", "https://www.google.com/device"),
            "expiresIn": int(data.get("expires_in", 1800)),
        }
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="ignore")[:240]
        return {"ok": False, "error": f"Google OAuth HTTP {exc.code}: {err_body}"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def poll_google_device_auth() -> Dict[str, Any]:
    cfg = _read_json(SYNC_CONFIG_FILE, {})
    client_id = str(cfg.get("clientId") or "").strip()
    client_secret = str(cfg.get("clientSecret") or "").strip()
    device_code = str(cfg.get("deviceCode") or "").strip()
    if not client_id or not device_code:
        return {"ok": False, "error": "Start sign-in first"}
    params = {
        "client_id": client_id,
        "device_code": device_code,
        "grant_type": "urn:ietf:params:oauth:grant-type:device_code",
    }
    if client_secret:
        params["client_secret"] = client_secret
    req = urllib.request.Request(
        "https://oauth2.googleapis.com/token",
        data=urllib.parse.urlencode(params).encode("utf-8"),
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    try:
        with urllib.request.urlopen(req, timeout=15) as resp:
            data = json.loads(resp.read().decode("utf-8"))
        cfg["accessToken"] = data.get("access_token", "")
        if data.get("refresh_token"):
            cfg["refreshToken"] = data["refresh_token"]
        cfg["tokenExpiresAt"] = int(time.time()) + int(data.get("expires_in", 3600)) - 60
        cfg.pop("deviceCode", None)
        _write_json(SYNC_CONFIG_FILE, cfg, mode=0o600)
        return {"ok": True, "connected": True}
    except urllib.error.HTTPError as exc:
        err_body = exc.read().decode("utf-8", errors="ignore")
        if "authorization_pending" in err_body:
            return {"ok": False, "pending": True, "error": "Waiting for approval in browser..."}
        return {"ok": False, "error": f"OAuth HTTP {exc.code}: {err_body[:200]}"}
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


def _get_valid_access_token(cfg: Dict[str, Any]) -> str:
    if cfg.get("accessToken") and time.time() < float(cfg.get("tokenExpiresAt") or 0):
        return str(cfg["accessToken"])
    refresh = str(cfg.get("refreshToken") or "")
    client_id = str(cfg.get("clientId") or "")
    if not refresh or not client_id:
        raise ValueError("Google Drive sync is not connected")
    params = {
        "client_id": client_id,
        "refresh_token": refresh,
        "grant_type": "refresh_token",
    }
    if cfg.get("clientSecret"):
        params["client_secret"] = str(cfg["clientSecret"])
    req = urllib.request.Request(
        "https://oauth2.googleapis.com/token",
        data=urllib.parse.urlencode(params).encode("utf-8"),
        headers={"Content-Type": "application/x-www-form-urlencoded"},
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    cfg["accessToken"] = data["access_token"]
    cfg["tokenExpiresAt"] = int(time.time()) + int(data.get("expires_in", 3600)) - 60
    _write_json(SYNC_CONFIG_FILE, cfg, mode=0o600)
    return str(cfg["accessToken"])


def merge_records_by_id(local_items: List[Dict[str, Any]], remote_items: List[Dict[str, Any]]) -> List[Dict[str, Any]]:
    """Last-write-wins merge by id (and URL dedupe for bookmarks) preserving tombstones."""
    merged: Dict[str, Dict[str, Any]] = {}
    for item in (local_items or []) + (remote_items or []):
        iid = str(item.get("id") or "")
        if not iid:
            continue
        prev = merged.get(iid)
        if prev is None or int(item.get("updatedAt") or 0) >= int(prev.get("updatedAt") or 0):
            merged[iid] = dict(item)
    return list(merged.values())


def sync_now_gdrive() -> Dict[str, Any]:
    """Perform end-to-end encrypted two-way merge of bookmarks + passwords with Google Drive appDataFolder."""
    with _VAULT_LOCK:
        if _UNLOCKED_PASSWORD is None:
            return {"ok": False, "error": "Unlock your Tech-Web Vault first (master password is used for E2EE sync)"}
        master_pw = _UNLOCKED_PASSWORD

    cfg = _read_json(SYNC_CONFIG_FILE, {})
    try:
        token = _get_valid_access_token(cfg)
        headers = {"Authorization": f"Bearer {token}"}

        # 1. Locate existing encrypted sync file in Google Drive appDataFolder
        q = urllib.parse.quote(f"name='{GDRIVE_SYNC_FILENAME}' and trashed=false")
        list_url = f"https://www.googleapis.com/drive/v3/files?spaces=appDataFolder&q={q}&fields=files(id,modifiedTime)"
        with urllib.request.urlopen(urllib.request.Request(list_url, headers=headers), timeout=15) as resp:
            files = json.loads(resp.read().decode("utf-8")).get("files") or []

        remote_file_id = files[0]["id"] if files else ""
        remote_bms: List[Dict[str, Any]] = []
        remote_pws: List[Dict[str, Any]] = []

        if remote_file_id:
            dl_url = f"https://www.googleapis.com/drive/v3/files/{remote_file_id}?alt=media"
            with urllib.request.urlopen(urllib.request.Request(dl_url, headers=headers), timeout=20) as resp:
                remote_env = json.loads(resp.read().decode("utf-8"))
            remote_plain = decrypt_envelope(remote_env, master_pw)
            remote_bms = list(remote_plain.get("bookmarks") or [])
            remote_pws = list(remote_plain.get("passwords") or [])

        # 2. Merge local & remote bookmarks + passwords
        merged_bms = merge_records_by_id(_load_all_bookmarks_raw(), remote_bms)
        _write_json(BOOKMARKS_FILE, merged_bms, mode=0o600)

        with _VAULT_LOCK:
            global _UNLOCKED_PASSWORDS
            _UNLOCKED_PASSWORDS = merge_records_by_id(_UNLOCKED_PASSWORDS, remote_pws)
            _persist_vault_locked()
            merged_pws = list(_UNLOCKED_PASSWORDS)

        # 3. Encrypt & upload merged snapshot to Google Drive appDataFolder
        payload = {
            "schema": 1,
            "updatedAt": int(time.time()),
            "bookmarks": merged_bms,
            "passwords": merged_pws,
        }
        enc_bytes = json.dumps(encrypt_envelope(payload, master_pw), separators=(",", ":")).encode("utf-8")

        if remote_file_id:
            up_url = f"https://www.googleapis.com/upload/drive/v3/files/{remote_file_id}?uploadType=media"
            up_req = urllib.request.Request(
                up_url,
                data=enc_bytes,
                method="PATCH",
                headers={**headers, "Content-Type": "application/json"},
            )
            with urllib.request.urlopen(up_req, timeout=20):
                pass
        else:
            boundary = "techweb_" + secrets.token_hex(8)
            meta = json.dumps({"name": GDRIVE_SYNC_FILENAME, "parents": ["appDataFolder"]}).encode("utf-8")
            body = (
                f"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".encode("utf-8")
                + meta
                + f"\r\n--{boundary}\r\nContent-Type: application/json\r\n\r\n".encode("utf-8")
                + enc_bytes
                + f"\r\n--{boundary}--\r\n".encode("utf-8")
            )
            up_req = urllib.request.Request(
                "https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart",
                data=body,
                method="POST",
                headers={**headers, "Content-Type": f"multipart/related; boundary={boundary}"},
            )
            with urllib.request.urlopen(up_req, timeout=20):
                pass

        now_ts = int(time.time())
        now_txt = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
        cfg["lastSyncAt"] = now_ts
        cfg["lastSyncText"] = now_txt
        _write_json(SYNC_CONFIG_FILE, cfg, mode=0o600)
        _export_bookmarks_to_chromium()

        return {
            "ok": True,
            "bookmarksCount": len([b for b in merged_bms if not b.get("deleted")]),
            "passwordsCount": len([p for p in merged_pws if not p.get("deleted")]),
            "lastSyncText": now_txt,
        }
    except Exception as exc:
        return {"ok": False, "error": str(exc)}


# === GitHub Releases Auto-Updater ===
# Checks ihusky02/Tech-Web (stable/alpha) releases, verifies SHA-256 checksums, and stages
# user-space runtime updates into ~/.local/share/harbour-tech-web/runtime/.
def _should_auto_check() -> bool:
    try:
        if UPDATE_META_FILE.is_file():
            data = json.loads(UPDATE_META_FILE.read_text(encoding="utf-8"))
            if (time.time() - float(data.get("lastCheck", 0))) < 86400:
                return False
    except Exception:
        pass
    return True


def _save_check_timestamp(latest_tag: str = "") -> None:
    try:
        USER_DATA_DIR.mkdir(parents=True, exist_ok=True)
        UPDATE_META_FILE.write_text(
            json.dumps({"lastCheck": time.time(), "latestTag": latest_tag}),
            encoding="utf-8",
        )
    except OSError:
        pass


def check_update(force: bool = True) -> None:
    if not force and not _should_auto_check():
        return

    def _worker() -> None:
        cur = get_current_version()
        ch_info = get_update_channel()
        repo = ch_info["repo"]
        channel = ch_info["channel"]
        api_url = (
            f"https://api.github.com/repos/{repo}/releases?per_page=5"
            if channel == "alpha"
            else f"https://api.github.com/repos/{repo}/releases/latest"
        )
        try:
            req = urllib.request.Request(
                api_url,
                headers={
                    "Accept": "application/vnd.github+json",
                    "User-Agent": f"Tech-Web/{cur}",
                },
            )
            with urllib.request.urlopen(req, timeout=10) as resp:
                raw_data = json.loads(resp.read(131072).decode("utf-8", errors="replace"))
            if isinstance(raw_data, list):
                valid = [r for r in raw_data if isinstance(r, dict) and not r.get("draft")]
                data = valid[0] if valid else {}
            else:
                data = raw_data if isinstance(raw_data, dict) else {}
            tag = str(data.get("tag_name") or "").strip()
            notes = str(data.get("body") or "").strip()[:1200]
            html_url = str(data.get("html_url") or f"https://github.com/{repo}/releases")
            dl_url = ""
            sha_url = ""
            sig_url = ""
            for asset in data.get("assets") or []:
                name = str(asset.get("name") or "")
                url = str(asset.get("browser_download_url") or "")
                if name.endswith(".tar.gz") and "Tech-Web" in name:
                    dl_url = url
                elif name.endswith(".tar.gz.sha256") and "Tech-Web" in name:
                    sha_url = url
                elif (name.endswith(".tar.gz.sig") or name.endswith(".tar.gz.ed25519")) and "Tech-Web" in name:
                    sig_url = url

            _save_check_timestamp(tag)
            has_upd, ch_switch = _evaluate_update(cur, tag, channel)
            _emit("updateCheckFinished", {
                "ok": True,
                "hasUpdate": has_upd,
                "channelSwitch": ch_switch,
                "currentVersion": cur,
                "latestVersion": tag.lstrip("vV") if tag else cur,
                "tag": tag,
                "notes": notes,
                "downloadUrl": dl_url,
                "sha256Url": sha_url,
                "sigUrl": sig_url,
                "htmlUrl": html_url,
                "channel": channel,
                "repo": repo,
                "error": "",
            })
        except urllib.error.HTTPError as exc:
            _emit("updateCheckFinished", {
                "ok": False,
                "hasUpdate": False,
                "currentVersion": cur,
                "latestVersion": cur,
                "tag": "",
                "notes": "",
                "downloadUrl": "",
                "sha256Url": "",
                "htmlUrl": f"https://github.com/{repo}/releases",
                "channel": channel,
                "repo": repo,
                "error": f"GitHub HTTP {exc.code}",
            })
        except Exception as exc:
            _emit("updateCheckFinished", {
                "ok": False,
                "hasUpdate": False,
                "currentVersion": cur,
                "latestVersion": cur,
                "tag": "",
                "notes": "",
                "downloadUrl": "",
                "sha256Url": "",
                "htmlUrl": f"https://github.com/{repo}/releases",
                "channel": channel,
                "repo": repo,
                "error": str(exc),
            })

    threading.Thread(target=_worker, daemon=True).start()


OTA_SIGNING_PUBKEY_PATH = Path("/usr/share/harbour-tech-web/ota_signing_pub.pem")
_MAX_OTA_EXTRACT_BYTES = 60 * 1024 * 1024
_MAX_OTA_EXTRACT_FILES = 2000


def _verify_ed25519_signature(data_path: Path, sig_path: Path, pubkey_path: Path) -> bool:
    """Verify a raw 64-byte (or base64-encoded) Ed25519 signature over data_path using openssl."""
    if not (data_path.is_file() and sig_path.is_file() and pubkey_path.is_file()):
        return False
    raw_sig = sig_path.read_bytes()
    if len(raw_sig) != 64:
        try:
            decoded = base64.b64decode(raw_sig.strip(), validate=True)
            if len(decoded) == 64:
                raw_sig = decoded
            else:
                return False
        except Exception:
            return False
    bin_sig = sig_path.with_suffix(".rawsig")
    try:
        bin_sig.write_bytes(raw_sig)
        proc = subprocess.run(
            [
                "openssl", "pkeyutl", "-verify",
                "-pubin", "-inkey", str(pubkey_path),
                "-rawin", "-in", str(data_path),
                "-sigfile", str(bin_sig),
            ],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            timeout=10,
            check=False,
        )
        return proc.returncode == 0
    except Exception:
        return False
    finally:
        try:
            if bin_sig.exists():
                bin_sig.unlink()
        except OSError:
            pass


def _safe_extract_ota_tar(tar_path: Path, extract_dir: Path) -> None:
    """Extract an OTA .tar.gz safely: regular files/dirs only, bounded size & count, normalized modes."""
    root_real = extract_dir.resolve()
    total_bytes = 0
    file_count = 0
    with tarfile.open(str(tar_path), "r:gz") as tf:
        for member in tf.getmembers():
            if not (member.isfile() or member.isdir()):
                continue
            file_count += 1
            if file_count > _MAX_OTA_EXTRACT_FILES:
                raise ValueError("Update archive exceeds maximum file count")
            norm = os.path.normpath(member.name)
            if norm in (".", "") or norm.startswith("..") or os.path.isabs(norm):
                raise ValueError(f"Unsafe archive entry: {member.name}")
            dst_path = (root_real / norm).resolve()
            if dst_path != root_real and root_real not in dst_path.parents:
                raise ValueError(f"Archive path traversal blocked: {member.name}")
            if member.isdir():
                dst_path.mkdir(parents=True, exist_ok=True)
                try:
                    os.chmod(str(dst_path), 0o755)
                except OSError:
                    pass
            else:
                if member.size < 0 or (total_bytes + member.size) > _MAX_OTA_EXTRACT_BYTES:
                    raise ValueError("Update archive exceeds maximum extracted size limit")
                dst_path.parent.mkdir(parents=True, exist_ok=True)
                src_fh = tf.extractfile(member)
                if src_fh is None:
                    continue
                with src_fh, dst_path.open("wb") as out_fh:
                    while True:
                        buf = src_fh.read(65536)
                        if not buf:
                            break
                        total_bytes += len(buf)
                        if total_bytes > _MAX_OTA_EXTRACT_BYTES:
                            raise ValueError("Update archive exceeds maximum extracted size limit")
                        out_fh.write(buf)
                try:
                    mode = 0o755 if (member.mode & 0o111) else 0o644
                    os.chmod(str(dst_path), mode)
                except OSError:
                    pass


def _download_streaming(url: str, dst: Path, max_bytes: int = 25 * 1024 * 1024) -> str:
    if not any(url.startswith(p) for p in ALLOWED_DL_PREFIXES):
        raise ValueError("Refused untrusted update download URL")
    h = hashlib.sha256()
    total = 0
    req = urllib.request.Request(url, headers={"User-Agent": f"Tech-Web/{get_current_version()}"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        final_url = str(resp.geturl() or "")
        if not any(final_url.startswith(p) for p in ALLOWED_DL_PREFIXES):
            raise ValueError("Refused untrusted redirect target URL")
        with dst.open("wb") as out:
            while True:
                chunk = resp.read(32768)
                if not chunk:
                    break
                total += len(chunk)
                if total > max_bytes:
                    raise ValueError("Update archive exceeds safety size limit")
                h.update(chunk)
                out.write(chunk)
    return h.hexdigest()


def _verify_ota_sha256_file(sha_path: Path, actual_sha: str) -> None:
    """Fail-closed SHA-256 verification requiring a valid 64-hex digest and constant-time match."""
    raw = sha_path.read_text(encoding="utf-8", errors="ignore").strip()
    tokens = raw.split()
    expected_sha = tokens[0].lower() if tokens else ""
    if not re.fullmatch(r"[0-9a-f]{64}", expected_sha):
        raise ValueError("Invalid or malformed SHA-256 checksum file")
    if not hmac.compare_digest(actual_sha.lower(), expected_sha):
        raise ValueError("SHA-256 checksum mismatch!")


def install_update(download_url: str, sha256_url: str = "", target_version: str = "", sig_url: str = "") -> None:
    def _worker() -> None:
        tmp_dir = USER_DATA_DIR / ".update_tmp"
        try:
            # Fail-closed: refuse OTA updates without a trusted SHA-256 checksum URL
            if not (sha256_url or "").strip():
                raise ValueError("Refused update without SHA-256 checksum verification URL")

            _emit("updateInstallProgress", {"stageKey": "downloading"})
            if tmp_dir.exists():
                shutil.rmtree(str(tmp_dir), ignore_errors=True)
            tmp_dir.mkdir(parents=True, exist_ok=True)

            tar_path = tmp_dir / "update.tar.gz"
            actual_sha = _download_streaming(download_url, tar_path)

            _emit("updateInstallProgress", {"stageKey": "verifying"})
            sha_path = tmp_dir / "update.sha256"
            _download_streaming(sha256_url, sha_path, max_bytes=4096)
            _verify_ota_sha256_file(sha_path, actual_sha)

            # Enforce Ed25519 signature verification whenever a pinned system public key is provisioned
            if OTA_SIGNING_PUBKEY_PATH.is_file():
                if not (sig_url or "").strip():
                    raise ValueError("Missing Ed25519 signature for signed OTA release")
                sig_path = tmp_dir / "update.tar.gz.sig"
                _download_streaming(sig_url, sig_path, max_bytes=4096)
                if not _verify_ed25519_signature(tar_path, sig_path, OTA_SIGNING_PUBKEY_PATH):
                    raise ValueError("Invalid Ed25519 signature on update archive")

            _emit("updateInstallProgress", {"stageKey": "extracting"})
            extract_dir = tmp_dir / "extracted"
            extract_dir.mkdir(parents=True, exist_ok=True)
            _safe_extract_ota_tar(tar_path, extract_dir)

            src_root = extract_dir
            if not (src_root / "qml").is_dir():
                subdirs = [d for d in extract_dir.iterdir() if d.is_dir() and (d / "qml").is_dir()]
                if not subdirs:
                    raise ValueError("Invalid update archive: missing qml/ directory")
                src_root = subdirs[0]

            staging = USER_DATA_DIR / "runtime.new"
            backup = USER_DATA_DIR / "runtime.old"
            if staging.exists():
                shutil.rmtree(str(staging), ignore_errors=True)
            staging.mkdir(parents=True, exist_ok=True)
            shutil.copytree(str(src_root / "qml"), str(staging / "qml"))
            if (src_root / "python").is_dir():
                shutil.copytree(str(src_root / "python"), str(staging / "python"))
            if (src_root / "engine").is_dir():
                shutil.copytree(str(src_root / "engine"), str(staging / "engine"))
                for sh in list((staging / "engine").glob("*.sh")) + list((staging / "engine").glob("*.py")):
                    try:
                        os.chmod(str(sh), 0o755)
                    except OSError:
                        pass
            ver_txt = _read_version_file(src_root / "VERSION") or target_version.lstrip("vV") or get_current_version()
            (staging / "VERSION").write_text(ver_txt + "\n", encoding="utf-8")

            if backup.exists():
                shutil.rmtree(str(backup), ignore_errors=True)
            if RUNTIME_DIR.exists():
                RUNTIME_DIR.rename(backup)
            staging.rename(RUNTIME_DIR)
            if backup.exists():
                shutil.rmtree(str(backup), ignore_errors=True)
            shutil.rmtree(str(tmp_dir), ignore_errors=True)

            _emit("updateInstallFinished", {"ok": True, "installedVersion": ver_txt, "error": ""})
        except Exception as exc:
            shutil.rmtree(str(tmp_dir), ignore_errors=True)
            _emit("updateInstallFinished", {"ok": False, "installedVersion": get_current_version(), "error": str(exc)})

    threading.Thread(target=_worker, daemon=True).start()


# === Opt-In Widevine L3 DRM Installer & Probe ===
# Downloads, verifies, and extracts ARM64 Widevine CDM from official Google Chrome packages,
# manages per-profile component hints, and runs live EME support probes.
def _widevine_so_path() -> Path:
    return WIDEVINE_DIR / "_platform_specific" / "linux_arm64" / "libwidevinecdm.so"


def _widevine_manifest_path() -> Path:
    return WIDEVINE_DIR / "manifest.json"


def _is_elf_aarch64(path: Path) -> bool:
    try:
        with path.open("rb") as fh:
            hdr = fh.read(20)
        if len(hdr) < 20:
            return False
        # ELF magic, 64-bit (2), little-endian (1), EM_AARCH64 (0x00B7)
        return hdr[:4] == b"\x7fELF" and hdr[4] == 2 and hdr[5] == 1 and hdr[18:20] == b"\xb7\x00"
    except OSError:
        return False


def _read_widevine_version() -> str:
    mf = _widevine_manifest_path()
    try:
        if mf.is_file():
            data = json.loads(mf.read_text(encoding="utf-8"))
            ver = str(data.get("version") or "").strip()
            if re.match(r"^[0-9]+(\.[0-9]+){1,4}$", ver):
                return ver
    except Exception:
        pass
    return ""


def _dir_size_mb(path: Path) -> float:
    total = 0
    if not path.exists():
        return 0.0
    for root, _dirs, files in os.walk(str(path)):
        for fn in files:
            try:
                total += os.path.getsize(os.path.join(root, fn))
            except OSError:
                pass
    return round(total / (1024.0 * 1024.0), 1)


def _sync_profile_widevine_hints(enabled: bool) -> None:
    """Write or remove Chromium's Widevine hint file across all profiles."""
    ver = _read_widevine_version()
    ready = enabled and bool(ver) and _widevine_so_path().is_file()
    if not PROFILES_DIR.is_dir():
        return
    hint_payload = json.dumps(
        {
            "LastBundledVersion": ver,
            "Path": "/usr/lib/chromium/WidevineCdm",
        },
        separators=(",", ":"),
    )
    for prof in PROFILES_DIR.iterdir():
        if not prof.is_dir():
            continue
        wv_dir = prof / "WidevineCdm"
        hint_file = wv_dir / "latest-component-updated-widevine-cdm"
        if ready:
            try:
                wv_dir.mkdir(parents=True, exist_ok=True)
                hint_file.write_text(hint_payload, encoding="utf-8")
                os.chmod(str(hint_file), 0o644)
            except OSError:
                pass
        else:
            try:
                if hint_file.exists():
                    hint_file.unlink()
            except OSError:
                pass


def get_drm_status() -> Dict[str, Any]:
    _ensure_dirs()
    settings = _read_json(SETTINGS_FILE, {})
    meta = _read_json(WIDEVINE_META_FILE, {})
    so_ok = _widevine_so_path().is_file() and _is_elf_aarch64(_widevine_so_path())
    ver = _read_widevine_version()
    installed = bool(so_ok and ver)
    enabled = bool(settings.get("drmEnabled", False)) and installed
    return {
        "ok": True,
        "installed": installed,
        "installing": _WIDEVINE_INSTALLING,
        "enabled": enabled,
        "version": ver,
        "chromeVersion": str(meta.get("chromeVersion") or ""),
        "cdmSha256": str(meta.get("cdmSha256") or ""),
        "sizeMb": _dir_size_mb(WIDEVINE_DIR) if installed else 0.0,
        "securityLevel": "Widevine L3 (Sandboxed CDM)" if installed else "",
        "arch": "linux_arm64",
        "source": "dl.google.com (Chrome Stable ARM64)",
        "installedAt": str(meta.get("installedAt") or ""),
    }


def set_drm_enabled(enabled: bool) -> Dict[str, Any]:
    _ensure_dirs()
    st = get_drm_status()
    want = bool(enabled) and bool(st["installed"])
    settings = _read_json(SETTINGS_FILE, {})
    settings["drmEnabled"] = want
    _write_json(SETTINGS_FILE, settings, mode=0o644)
    _sync_profile_widevine_hints(want)
    return get_drm_status()


def uninstall_widevine_drm() -> Dict[str, Any]:
    global _WIDEVINE_INSTALLING
    with _WIDEVINE_LOCK:
        if _WIDEVINE_INSTALLING:
            return {"ok": False, "error": "Widevine installation in progress"}
    _ensure_dirs()
    if WIDEVINE_DIR.exists():
        shutil.rmtree(str(WIDEVINE_DIR), ignore_errors=True)
    try:
        if WIDEVINE_META_FILE.exists():
            WIDEVINE_META_FILE.unlink()
    except OSError:
        pass
    settings = _read_json(SETTINGS_FILE, {})
    settings["drmEnabled"] = False
    _write_json(SETTINGS_FILE, settings, mode=0o644)
    _sync_profile_widevine_hints(False)
    return get_drm_status()


def _http_get_bytes_verified(url: str, max_bytes: int = 2 * 1024 * 1024, timeout: int = 30) -> bytes:
    if not url.startswith(ALLOWED_WIDEVINE_PREFIXES):
        raise ValueError(f"Blocked non-Google DRM URL: {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "Tech-Web-DRM-Updater/1.0"})
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        final_url = resp.geturl()
        if not final_url.startswith(ALLOWED_WIDEVINE_PREFIXES):
            raise ValueError(f"Blocked redirect outside dl.google.com: {final_url}")
        buf = bytearray()
        while True:
            chunk = resp.read(65536)
            if not chunk:
                break
            buf.extend(chunk)
            if len(buf) > max_bytes:
                raise ValueError("Metadata response exceeds safety limit")
        return bytes(buf)


def _fetch_google_chrome_arm64_manifest() -> Dict[str, Any]:
    """Fetch and cross-verify Google Chrome arm64 package metadata via InRelease -> Packages."""
    inrelease = _http_get_bytes_verified(
        f"{GOOGLE_CHROME_DEB_BASE}/dists/stable/InRelease",
        max_bytes=256 * 1024,
    ).decode("utf-8", errors="replace")

    expected_pkg_sha = ""
    in_sha256 = False
    for raw_line in inrelease.splitlines():
        line = raw_line.strip()
        if line == "SHA256:":
            in_sha256 = True
            continue
        if in_sha256:
            if not raw_line.startswith((" ", "\t")):
                in_sha256 = False
                continue
            parts = line.split()
            if len(parts) >= 3 and parts[2] == "main/binary-arm64/Packages":
                if re.match(r"^[0-9a-fA-F]{64}$", parts[0]):
                    expected_pkg_sha = parts[0].lower()
                    break

    if not expected_pkg_sha:
        raise ValueError("Could not locate main/binary-arm64/Packages SHA-256 in Google InRelease")

    pkg_bytes = _http_get_bytes_verified(
        f"{GOOGLE_CHROME_DEB_BASE}/dists/stable/main/binary-arm64/Packages",
        max_bytes=2 * 1024 * 1024,
    )
    actual_pkg_sha = hashlib.sha256(pkg_bytes).hexdigest().lower()
    if actual_pkg_sha != expected_pkg_sha:
        raise ValueError("Google Packages index SHA-256 mismatch against InRelease!")

    text = pkg_bytes.decode("utf-8", errors="replace")
    stanzas = re.split(r"\r?\n\r?\n", text)
    found: Dict[str, str] = {}
    for st in stanzas:
        fields: Dict[str, str] = {}
        for line in st.splitlines():
            if ":" in line and not line.startswith((" ", "\t")):
                k, v = line.split(":", 1)
                fields[k.strip()] = v.strip()
        if fields.get("Package") == "google-chrome-stable" and fields.get("Architecture") == "arm64":
            found = fields
            break

    if not found:
        raise ValueError("google-chrome-stable (arm64) not found in Google APT repository")

    filename = found.get("Filename", "")
    sha256_hex = found.get("SHA256", "").lower()
    version = found.get("Version", "")
    size = int(found.get("Size", "0") or "0")

    if (
        not filename.startswith("pool/main/g/google-chrome-stable/")
        or not filename.endswith("_arm64.deb")
        or ".." in filename
        or not re.match(r"^[0-9a-f]{64}$", sha256_hex)
        or not (30_000_000 <= size <= 350_000_000)
    ):
        raise ValueError("Invalid Google Chrome package metadata")

    return {
        "version": version,
        "filename": filename,
        "url": f"{GOOGLE_CHROME_DEB_BASE}/{filename}",
        "size": size,
        "sha256": sha256_hex,
    }


def _extract_widevine_from_deb(deb_path: Path, dest_dir: Path) -> Dict[str, Any]:
    """Pure-Python allowlist-only extraction of WidevineCdm from an official Chrome .deb."""
    allowed_rel_files = {
        "manifest.json": 512 * 1024,
        "LICENSE": 512 * 1024,
        "_platform_specific/linux_arm64/libwidevinecdm.so": 45 * 1024 * 1024,
        "_platform_specific/linux_arm64/libwidevinecdm.so.sig": 512 * 1024,
    }
    prefix = "opt/google/chrome/WidevineCdm/"

    with deb_path.open("rb") as fh:
        magic = fh.read(8)
        if magic != b"!<arch>\n":
            raise ValueError("Invalid .deb archive magic")

        data_offset = -1
        data_size = 0
        data_comp = ""
        while True:
            hdr = fh.read(60)
            if not hdr or len(hdr) < 60:
                break
            if hdr[58:60] != b"`\n":
                raise ValueError("Corrupt .deb ar header")
            name = hdr[0:16].decode("ascii", errors="replace").strip().rstrip("/")
            size = int(hdr[48:58].decode("ascii", errors="replace").strip())
            pos = fh.tell()
            if name in ("data.tar.xz", "data.tar.gz", "data.tar.bz2"):
                data_offset = pos
                data_size = size
                data_comp = name.rsplit(".", 1)[1]
                break
            fh.seek(pos + size + (size % 2))

        if data_offset < 0:
            raise ValueError("No supported data.tar.* member found in .deb")

        class _BoundedSlice(io.RawIOBase):
            def __init__(self, raw, start: int, length: int) -> None:
                self._raw = raw
                self._raw.seek(start)
                self._rem = length

            def readable(self) -> bool:
                return True

            def readinto(self, b) -> int:
                if self._rem <= 0:
                    return 0
                mv = memoryview(b).cast("B")
                n = min(len(mv), self._rem)
                data = self._raw.read(n)
                got = len(data)
                mv[:got] = data
                self._rem -= got
                return got

        dest_dir.mkdir(parents=True, exist_ok=True)
        extracted: List[str] = []

        bounded = io.BufferedReader(_BoundedSlice(fh, data_offset, data_size), buffer_size=131072)
        if data_comp == "xz":
            decompressed = lzma.LZMAFile(bounded, mode="r")
            tar_mode = "r|"
        elif data_comp == "gz":
            decompressed = bounded
            tar_mode = "r|gz"
        else:
            decompressed = bounded
            tar_mode = "r|bz2"

        try:
            with tarfile.open(fileobj=decompressed, mode=tar_mode) as tf:
                for member in tf:
                    if not member.isfile():
                        continue
                    clean = member.name.lstrip("./").lstrip("/")
                    if not clean.startswith(prefix):
                        continue
                    rel = clean[len(prefix):]
                    if ".." in rel.split("/") or rel.startswith("/"):
                        raise ValueError(f"Unsafe Widevine archive path: {member.name}")
                    max_sz = allowed_rel_files.get(rel)
                    if max_sz is None:
                        continue
                    if member.size <= 0 or member.size > max_sz:
                        raise ValueError(f"Unexpected file size for {rel}: {member.size}")
                    src_f = tf.extractfile(member)
                    if src_f is None:
                        continue
                    out_path = dest_dir / rel
                    out_path.parent.mkdir(parents=True, exist_ok=True)
                    with out_path.open("wb") as out_f:
                        shutil.copyfileobj(src_f, out_f, length=65536)
                    os.chmod(str(out_path), 0o755 if rel.endswith(".so") else 0o644)
                    extracted.append(rel)
        finally:
            if data_comp == "xz":
                try:
                    decompressed.close()
                except Exception:
                    pass

    mf_path = dest_dir / "manifest.json"
    so_path = dest_dir / "_platform_specific" / "linux_arm64" / "libwidevinecdm.so"
    if not mf_path.is_file() or not so_path.is_file():
        raise ValueError("WidevineCdm files missing from Google Chrome arm64 package")

    mf = json.loads(mf_path.read_text(encoding="utf-8"))
    ver = str(mf.get("version") or "").strip()
    if not re.match(r"^[0-9]+(\.[0-9]+){1,4}$", ver):
        raise ValueError(f"Invalid Widevine manifest version: {ver}")

    if not _is_elf_aarch64(so_path):
        raise ValueError("Extracted libwidevinecdm.so is not a valid 64-bit ARM64 ELF binary")

    h = hashlib.sha256()
    with so_path.open("rb") as sf:
        for chunk in iter(lambda: sf.read(65536), b""):
            h.update(chunk)

    return {
        "version": ver,
        "cdmSha256": h.hexdigest(),
        "files": extracted,
    }


def install_widevine_drm() -> Dict[str, Any]:
    global _WIDEVINE_INSTALLING
    with _WIDEVINE_LOCK:
        if _WIDEVINE_INSTALLING:
            return {"ok": False, "error": "Widevine installation already running"}
        _WIDEVINE_INSTALLING = True

    def _worker() -> None:
        global _WIDEVINE_INSTALLING
        tmp_dir = ENGINE_DIR / ".widevine_tmp"
        try:
            _ensure_dirs()
            _emit("drmInstallProgress", {
                "stage": "metadata",
                "percent": 5,
                "message": "Verifying Google Chrome ARM64 APT metadata...",
            })
            meta = _fetch_google_chrome_arm64_manifest()

            if tmp_dir.exists():
                shutil.rmtree(str(tmp_dir), ignore_errors=True)
            tmp_dir.mkdir(parents=True, exist_ok=True)
            deb_path = tmp_dir / "chrome_arm64.deb"

            url = meta["url"]
            expected_size = int(meta["size"])
            expected_sha = str(meta["sha256"]).lower()
            if not url.startswith(ALLOWED_WIDEVINE_PREFIXES):
                raise ValueError("Blocked non-Google download URL")

            req = urllib.request.Request(url, headers={"User-Agent": "Tech-Web-DRM-Updater/1.0"})
            h = hashlib.sha256()
            total_read = 0
            last_pct = -1
            with urllib.request.urlopen(req, timeout=90) as resp, deb_path.open("wb") as out:
                final_url = resp.geturl()
                if not final_url.startswith(ALLOWED_WIDEVINE_PREFIXES):
                    raise ValueError(f"Blocked redirect: {final_url}")
                while True:
                    chunk = resp.read(131072)
                    if not chunk:
                        break
                    total_read += len(chunk)
                    if total_read > expected_size + 1024:
                        raise ValueError("Downloaded .deb exceeded expected size")
                    h.update(chunk)
                    out.write(chunk)
                    pct = 10 + int(min(1.0, total_read / max(1, expected_size)) * 65)
                    if pct != last_pct and (pct % 5 == 0 or pct >= 75):
                        last_pct = pct
                        mb_done = total_read / (1024.0 * 1024.0)
                        mb_tot = expected_size / (1024.0 * 1024.0)
                        _emit("drmInstallProgress", {
                            "stage": "downloading",
                            "percent": pct,
                            "message": f"Downloading Google Widevine package ({mb_done:.1f} / {mb_tot:.1f} MB)...",
                        })

            _emit("drmInstallProgress", {
                "stage": "verifying",
                "percent": 78,
                "message": "Verifying SHA-256 signature...",
            })
            actual_sha = h.hexdigest().lower()
            if total_read != expected_size or actual_sha != expected_sha:
                raise ValueError("SHA-256 or byte size mismatch for Google Chrome ARM64 package!")

            _emit("drmInstallProgress", {
                "stage": "extracting",
                "percent": 85,
                "message": "Extracting sandboxed WidevineCdm (linux_arm64)...",
            })
            staging = ENGINE_DIR / "widevine.new"
            backup = ENGINE_DIR / "widevine.old"
            if staging.exists():
                shutil.rmtree(str(staging), ignore_errors=True)
            info = _extract_widevine_from_deb(deb_path, staging)

            if backup.exists():
                shutil.rmtree(str(backup), ignore_errors=True)
            if WIDEVINE_DIR.exists():
                WIDEVINE_DIR.rename(backup)
            staging.rename(WIDEVINE_DIR)
            if backup.exists():
                shutil.rmtree(str(backup), ignore_errors=True)

            now_iso = datetime.datetime.now().strftime("%Y-%m-%d %H:%M")
            _write_json(
                WIDEVINE_META_FILE,
                {
                    "version": info["version"],
                    "chromeVersion": meta["version"],
                    "debSha256": expected_sha,
                    "cdmSha256": info["cdmSha256"],
                    "files": info["files"],
                    "installedAt": now_iso,
                },
                mode=0o644,
            )

            settings = _read_json(SETTINGS_FILE, {})
            settings["drmEnabled"] = True
            _write_json(SETTINGS_FILE, settings, mode=0o644)
            _sync_profile_widevine_hints(True)

            shutil.rmtree(str(tmp_dir), ignore_errors=True)
            with _WIDEVINE_LOCK:
                _WIDEVINE_INSTALLING = False
            st = get_drm_status()
            _emit("drmInstallFinished", {"ok": True, "status": st, "error": ""})
        except Exception as exc:
            shutil.rmtree(str(tmp_dir), ignore_errors=True)
            with _WIDEVINE_LOCK:
                _WIDEVINE_INSTALLING = False
            err_msg = str(exc).strip() or type(exc).__name__
            _emit("drmInstallFinished", {"ok": False, "status": get_drm_status(), "error": err_msg})
        finally:
            with _WIDEVINE_LOCK:
                _WIDEVINE_INSTALLING = False

    threading.Thread(target=_worker, daemon=True).start()
    return {"ok": True, "started": True}


def probe_drm_support() -> Dict[str, Any]:
    """Run a live sandboxed Chromium EME + MSE codec self-test on 127.0.0.1."""
    st = get_drm_status()
    chrom = ROOTFS_DIR / "usr" / "lib" / "chromium" / "chromium"
    if not chrom.is_file():
        return {"ok": False, "error": "Chromium engine is not installed"}

    probe_html = """<!doctype html><html><body><pre id="out">PENDING</pre><script>
(async () => {
  const mseCodecs = [
    'video/mp4; codecs="avc1.42E01E"',
    'video/mp4; codecs="avc1.640028"',
    'audio/mp4; codecs="mp4a.40.2"',
    'video/webm; codecs="vp9"',
    'video/webm; codecs="av01.0.04M.08"',
    'audio/webm; codecs="opus"'
  ];
  const mse = {};
  for (const c of mseCodecs) {
    mse[c] = (typeof MediaSource !== 'undefined') ? MediaSource.isTypeSupported(c) : false;
  }
  const out = { mse, widevine: false, widevineCenc: false, widevineCbcs: false, clearKey: false, widevineErr: '' };
  if (navigator.requestMediaKeySystemAccess) {
    try {
      await navigator.requestMediaKeySystemAccess('com.widevine.alpha', [{
        initDataTypes: ['cenc'],
        audioCapabilities: [{ contentType: 'audio/mp4; codecs="mp4a.40.2"', robustness: 'SW_SECURE_CRYPTO' }],
        videoCapabilities: [{ contentType: 'video/mp4; codecs="avc1.42E01E"', robustness: 'SW_SECURE_CRYPTO' }]
      }]);
      out.widevine = true;
      out.widevineCenc = true;
    } catch (e) {
      out.widevineErr = String(e && e.message || e);
    }
    try {
      await navigator.requestMediaKeySystemAccess('com.widevine.alpha', [{
        initDataTypes: ['cenc'],
        audioCapabilities: [{ contentType: 'audio/mp4; codecs="mp4a.40.2"', encryptionScheme: 'cbcs', robustness: 'SW_SECURE_CRYPTO' }],
        videoCapabilities: [{ contentType: 'video/mp4; codecs="avc1.640028"', encryptionScheme: 'cbcs', robustness: 'SW_SECURE_CRYPTO' }]
      }]);
      out.widevineCbcs = true;
    } catch (e) {}
    try {
      await navigator.requestMediaKeySystemAccess('org.w3.clearkey', [{
        initDataTypes: ['cenc'],
        videoCapabilities: [{ contentType: 'video/mp4; codecs="avc1.42E01E"' }]
      }]);
      out.clearKey = true;
    } catch (e) {}
  }
  document.getElementById('out').textContent = JSON.stringify(out);
})();
</script></body></html>"""

    class _ProbeHandler(http.server.BaseHTTPRequestHandler):
        def do_GET(self) -> None:
            body = probe_html.encode("utf-8")
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format: str, *args: Any) -> None:
            pass

    srv = http.server.HTTPServer(("127.0.0.1", 0), _ProbeHandler)
    port = srv.server_address[1]
    srv_thread = threading.Thread(target=srv.serve_forever, daemon=True)
    srv_thread.start()

    prof_tmp = ENGINE_DIR / f".drm_probe_{os.getpid()}"
    try:
        if prof_tmp.exists():
            shutil.rmtree(str(prof_tmp), ignore_errors=True)
        prof_tmp.mkdir(parents=True, exist_ok=True)
        use_wv = bool(st["installed"] and st["enabled"])
        if use_wv:
            wv_hint_dir = prof_tmp / "WidevineCdm"
            wv_hint_dir.mkdir(parents=True, exist_ok=True)
            (wv_hint_dir / "latest-component-updated-widevine-cdm").write_text(
                json.dumps({"LastBundledVersion": st["version"], "Path": "/usr/lib/chromium/WidevineCdm"}),
                encoding="utf-8",
            )

        wv_host_arg = str(WIDEVINE_DIR) if use_wv else ""
        script = r"""
set -e
PATH=/usr/sbin:/sbin:/usr/bin:/bin
ROOTFS="$1"; PROF="$2"; WV="$3"; PORT="$4"
mount --make-rprivate / 2>/dev/null || true
mkdir -p "$ROOTFS/oldroot" "$ROOTFS/tmp" "$ROOTFS/techweb-probe-prof"
mount --bind "$ROOTFS" "$ROOTFS"
mount --rbind /proc "$ROOTFS/proc" 2>/dev/null || true
mount --rbind /dev "$ROOTFS/dev" 2>/dev/null || true
mount --bind "$PROF" "$ROOTFS/techweb-probe-prof"
if [ -n "$WV" ] && [ -d "$WV" ]; then
    mkdir -p "$ROOTFS/usr/lib/chromium/WidevineCdm"
    mount --bind "$WV" "$ROOTFS/usr/lib/chromium/WidevineCdm"
    mount -o remount,bind,ro "$ROOTFS/usr/lib/chromium/WidevineCdm" 2>/dev/null || true
fi
cd "$ROOTFS"
pivot_root . oldroot
umount -l /oldroot 2>/dev/null || true
exec /usr/bin/env -i HOME=/techweb-probe-prof PATH=/usr/bin:/bin LANG=C.UTF-8 \
    /usr/lib/chromium/chromium \
    --headless --disable-gpu --no-first-run \
    --user-data-dir=/techweb-probe-prof \
    --virtual-time-budget=4000 \
    --dump-dom "http://127.0.0.1:${PORT}/"
"""
        res = subprocess.run(
            ["unshare", "-U", "-c", "--keep-caps", "-m", "/bin/sh", "-c", script, "_", str(ROOTFS_DIR), str(prof_tmp), wv_host_arg, str(port)],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            timeout=20,
            check=False,
        )
        html_out = res.stdout.decode("utf-8", errors="replace")
        m = re.search(r'<pre id="out">(.*?)</pre>', html_out, re.DOTALL)
        if not m:
            return {"ok": False, "error": "Chromium EME probe returned no result"}
        raw_json = m.group(1).replace("&quot;", '"').replace("&amp;", "&").strip()
        if raw_json == "PENDING":
            return {"ok": False, "error": "EME probe timed out before completing"}
        parsed = json.loads(raw_json)
        return {
            "ok": True,
            "widevine": bool(parsed.get("widevine")),
            "widevineCenc": bool(parsed.get("widevineCenc")),
            "widevineCbcs": bool(parsed.get("widevineCbcs")),
            "widevineErr": str(parsed.get("widevineErr") or ""),
            "clearKey": bool(parsed.get("clearKey")),
            "mse": parsed.get("mse") or {},
            "drmEnabled": st["enabled"],
            "widevineInstalled": st["installed"],
            "widevineVersion": st["version"],
            "securityLevel": st["securityLevel"],
        }
    except Exception as exc:
        return {"ok": False, "error": str(exc)}
    finally:
        srv.shutdown()
        srv.server_close()
        shutil.rmtree(str(prof_tmp), ignore_errors=True)


def run_drm_probe_async() -> Dict[str, Any]:
    def _worker() -> None:
        res = probe_drm_support()
        _emit("drmProbeFinished", res)

    threading.Thread(target=_worker, daemon=True).start()
    return {"ok": True, "started": True}


# ============================================================================
# 8. Site Permissions & Device Sensors Control
# ============================================================================

DEFAULT_SITE_PERMISSIONS: Dict[str, int] = {
    "geolocation": 3,          # 3 = Ask, 2 = Block, 1 = Allow
    "media_stream_camera": 3,  # Ask
    "media_stream_mic": 3,     # Ask
    "sensors": 2,              # 2 = Block by default (accelerometer/gyroscope/light), 1 = Allow
    "notifications": 2,        # Block by default
    "clipboard": 3,            # Ask
}

_PERM_ALLOWED_VALUES: Dict[str, Tuple[int, ...]] = {
    "geolocation": (1, 2, 3),
    "media_stream_camera": (1, 2, 3),
    "media_stream_mic": (1, 2, 3),
    "sensors": (1, 2),
    "notifications": (1, 2, 3),
    "clipboard": (1, 2, 3),
}


# === Site Permissions & Privacy Defaults ===
# Reads, persists, and syncs default content-setting policies (geolocation, camera, mic, sensors,
# notifications, clipboard) into Chromium's Default/Preferences file.
def _apply_permissions_to_profile(perms: Dict[str, int], clear_exceptions: bool = False) -> None:
    def_dir = PROFILES_DIR / "default" / "Default"
    pref_path = def_dir / "Preferences"
    try:
        def_dir.mkdir(parents=True, exist_ok=True)
        data = json.loads(pref_path.read_text(encoding="utf-8")) if pref_path.is_file() else {}
        if not isinstance(data, dict):
            data = {}
        prof = data.get("profile")
        if not isinstance(prof, dict):
            prof = {}
            data["profile"] = prof
        dcs = prof.get("default_content_setting_values")
        if not isinstance(dcs, dict):
            dcs = {}
            prof["default_content_setting_values"] = dcs
        for k, v in perms.items():
            dcs[k] = int(v)
        if clear_exceptions:
            cs = prof.get("content_settings")
            if isinstance(cs, dict):
                exc = cs.get("exceptions")
                if isinstance(exc, dict):
                    for k in list(DEFAULT_SITE_PERMISSIONS.keys()) + ["geolocation_with_options", "permission_autoblocking_data"]:
                        exc[k] = {}
        tmp = pref_path.with_suffix(".perm.tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        tmp.replace(pref_path)
    except Exception:
        pass


def get_site_permissions() -> Dict[str, Any]:
    _ensure_dirs()
    settings = _read_json(SETTINGS_FILE, {})
    saved = settings.get("sitePermissions") if isinstance(settings.get("sitePermissions"), dict) else {}
    perms: Dict[str, int] = {}
    for k, default_v in DEFAULT_SITE_PERMISSIONS.items():
        try:
            v = int(saved.get(k, default_v))
        except Exception:
            v = default_v
        if v not in _PERM_ALLOWED_VALUES[k]:
            v = default_v
        perms[k] = v
    return {"ok": True, "permissions": perms}


def save_site_permissions(
    geolocation: int = 3,
    camera: int = 3,
    mic: int = 3,
    sensors: int = 2,
    notifications: int = 2,
    clipboard: int = 3,
) -> Dict[str, Any]:
    _ensure_dirs()
    raw = {
        "geolocation": geolocation,
        "media_stream_camera": camera,
        "media_stream_mic": mic,
        "sensors": sensors,
        "notifications": notifications,
        "clipboard": clipboard,
    }
    perms: Dict[str, int] = {}
    for k, default_v in DEFAULT_SITE_PERMISSIONS.items():
        try:
            v = int(raw[k])
        except Exception:
            v = default_v
        perms[k] = v if v in _PERM_ALLOWED_VALUES[k] else default_v

    settings = _read_json(SETTINGS_FILE, {})
    settings["sitePermissions"] = perms
    _write_json(SETTINGS_FILE, settings, mode=0o644)
    _apply_permissions_to_profile(perms, clear_exceptions=False)
    return {"ok": True, "permissions": perms}


def clear_site_permission_overrides() -> Dict[str, Any]:
    cur = get_site_permissions()["permissions"]
    _apply_permissions_to_profile(cur, clear_exceptions=True)
    return {"ok": True, "permissions": cur}
