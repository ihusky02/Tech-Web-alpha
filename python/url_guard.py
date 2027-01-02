#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Shared URL canonicalization, scheme allowlisting, and Unicode/IDNA sanitization
for Tech-Web (OWASP WSTG v4.2 Appendix D — Encoded Injection defense).

Rule: Canonicalize First, Validate Second (CWE-180).
"""

from __future__ import annotations

import re
import unicodedata
import urllib.parse
from typing import Tuple

# C0 controls (except optionally LF) + DEL + Unicode BiDi override/isolate marks
_CTRL_ALL_RE = re.compile(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")
_CTRL_KEEP_NL_RE = re.compile(r"[\x00-\x09\x0b-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")
_URL_STRIP_RE = re.compile(r"[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+")
_EXPLICIT_SCHEME_RE = re.compile(r"^[a-zA-Z][a-zA-Z0-9+.-]*:")
_ALLOWED_HTTP_SCHEMES = ("http", "https")

_DANGEROUS_SCHEMES = frozenset({
    "chrome",
    "chrome-extension",
    "chrome-untrusted",
    "chrome-search",
    "devtools",
    "view-source",
    "file",
    "filesystem",
    "javascript",
    "vbscript",
    "data",
    "blob",
})

_BLOCKED_ABOUT_TARGETS = frozenset({
    "settings",
    "extensions",
    "flags",
    "policy",
    "inspect",
    "chrome-urls",
    "downloads",
    "history",
    "bookmarks",
    "password-manager",
    "sync-internals",
    "net-internals",
    "prefs-internals",
    "local-state",
    "version",
    "gpu",
    "crash",
    "kill",
})


def strip_control_and_bidi(val: object, max_len: int = 200, allow_newline: bool = False) -> str:
    """Remove C0 control characters and Unicode BiDi spoofing marks."""
    raw = str(val or "")
    if allow_newline:
        raw = raw.replace("\r\n", "\n").replace("\r", "\n")
        cleaned = _CTRL_KEEP_NL_RE.sub("", raw)
        cleaned = re.sub(r"\n{3,}", "\n\n", cleaned).strip()
    else:
        cleaned = _CTRL_ALL_RE.sub(" ", raw)
        cleaned = re.sub(r"\s+", " ", cleaned).strip()
    return cleaned[:max_len]


def _iterative_unquote(text: str, max_passes: int = 3) -> str:
    cur = text
    for _ in range(max_passes):
        nxt = urllib.parse.unquote(cur)
        if nxt == cur:
            break
        cur = nxt
    return cur


def canonicalize_for_policy(raw: str) -> str:
    """Canonicalize an untrusted URL string before security policy checks.

    Matches WHATWG / Chromium GURL normalization: strips C0/TAB/CR/LF and BiDi marks,
    applies Unicode NFKC normalization, iteratively percent-decodes scheme/host obfuscation,
    and normalizes backslashes in the scheme/authority prefix.
    """
    s = _URL_STRIP_RE.sub("", str(raw or "")).strip()
    if not s:
        return ""
    s = unicodedata.normalize("NFKC", s)
    # Decode up to 3 layers of percent-encoding so %73 / %2573 / %3a cannot evade checks
    s = _iterative_unquote(s, max_passes=3)
    s = _URL_STRIP_RE.sub("", s).strip()
    # Normalize backslashes before any query/fragment (e.g. chrome:\\settings -> chrome://settings)
    q_idx = len(s)
    for sep in ("?", "#"):
        pos = s.find(sep)
        if pos != -1 and pos < q_idx:
            q_idx = pos
    prefix = s[:q_idx].replace("\\", "/")
    return prefix + s[q_idx:]


def is_dangerous_or_internal_url(raw: str, allow_about_blank: bool = True) -> bool:
    """Return True if raw URL resolves (after full canonicalization) to an internal
    browser page or dangerous non-HTTP(S) scheme (CWE-180 / CWE-184).
    """
    canon = canonicalize_for_policy(raw)
    if not canon:
        return False
    low = canon.lower()

    if allow_about_blank and low == "about:blank":
        return False

    if low.startswith("about:"):
        target = low[len("about:"):].strip().lstrip("/")
        if target in ("", "blank") and allow_about_blank:
            return False
        if target in _BLOCKED_ABOUT_TARGETS or target != "blank":
            return True

    if _EXPLICIT_SCHEME_RE.match(low):
        scheme = low.split(":", 1)[0]
        if scheme in _ALLOWED_HTTP_SCHEMES:
            # Verify it actually uses // and has a host (blocks e.g. malformed http:javascript:...)
            try:
                parsed = urllib.parse.urlsplit(canon)
                if parsed.scheme.lower() in _ALLOWED_HTTP_SCHEMES and parsed.hostname:
                    return False
            except ValueError:
                return True
            return False
        if scheme in _DANGEROUS_SCHEMES:
            return True
        # Any other unknown explicit scheme with :// (e.g. custom internal schemes)
        if "://" in low:
            return True
    return False


def is_safe_http_url(raw: str) -> bool:
    """Strict allowlist check: accepts ONLY valid http:// or https:// URLs with a hostname."""
    s = _URL_STRIP_RE.sub("", str(raw or "")).strip()
    if not s:
        return False
    # Reject obfuscated schemes before parsing
    canon = canonicalize_for_policy(s)
    if is_dangerous_or_internal_url(canon, allow_about_blank=False):
        return False
    try:
        parsed = urllib.parse.urlsplit(s)
    except ValueError:
        return False
    if parsed.scheme.lower() not in _ALLOWED_HTTP_SCHEMES:
        return False
    if not parsed.netloc or not parsed.hostname:
        return False
    # Reject whitespace or backslashes in scheme/authority
    if any(ch in parsed.netloc for ch in (" ", "\t", "\r", "\n", "\\")):
        return False
    return True


_UNSAFE_URL_CHARS = str.maketrans({
    '"': "%22",
    "\\": "%5C",
    "<": "%3C",
    ">": "%3E",
})


def sanitize_http_url(raw: str, max_len: int = 2048) -> str:
    """Return a cleaned http(s) URL or empty string if the input fails strict allowlisting."""
    s = _URL_STRIP_RE.sub("", str(raw or "")).strip()
    if not s or not is_safe_http_url(s):
        return ""
    try:
        p = urllib.parse.urlsplit(s)
    except ValueError:
        return ""
    if any(ch in p.netloc for ch in ('"', "'", "<", ">")):
        return ""
    cleaned = urllib.parse.urlunsplit((
        p.scheme,
        p.netloc,
        p.path.translate(_UNSAFE_URL_CHARS),
        p.query.translate(_UNSAFE_URL_CHARS),
        p.fragment.translate(_UNSAFE_URL_CHARS),
    ))
    return cleaned[:max_len]


def canonical_host_idna(raw_url: str) -> Tuple[str, str]:
    """Return (scheme, canonical_ascii_domain) using percent-decoding + NFKC + IDNA Punycode.

    Never raises on malformed URLs (prevents UnboundLocalError and homoglyph spoofing).
    """
    s = _URL_STRIP_RE.sub("", str(raw_url or "")).strip()
    if not s:
        return ("", "")
    try:
        parsed = urllib.parse.urlsplit(s)
    except ValueError:
        return ("", "")
    scheme = (parsed.scheme or "").lower()
    raw_host = parsed.hostname or ""
    if not raw_host:
        return (scheme, "")
    decoded = _iterative_unquote(raw_host, max_passes=2)
    decoded = _URL_STRIP_RE.sub("", unicodedata.normalize("NFKC", decoded)).strip().lower().rstrip(".")
    if decoded.startswith("www."):
        decoded = decoded[4:]
    if not decoded:
        return (scheme, "")
    try:
        ascii_host = decoded.encode("idna").decode("ascii").lower()
    except (UnicodeError, ValueError):
        ascii_host = decoded
    return (scheme, ascii_host)
