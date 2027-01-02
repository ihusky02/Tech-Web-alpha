#!/usr/bin/env python3
"""Security regression tests for Tech-Web hardening (SEC-001 through SEC-006)."""

from __future__ import annotations

import hashlib
import importlib.util
import io
import json
import os
import subprocess
import sys
import tarfile
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "python"))
import techweb_backend as tw  # noqa: E402

BRIDGE_PATH = ROOT / "engine" / "techweb-control-bridge.py"
_spec = importlib.util.spec_from_file_location("techweb_bridge_sec", str(BRIDGE_PATH))
bridge = importlib.util.module_from_spec(_spec)
assert _spec is not None and _spec.loader is not None
_spec.loader.exec_module(bridge)


class TestSecurityHardening(unittest.TestCase):
    # === SEC-001: Bridge Authentication, Scope Separation, Host & Origin Enforcement ===
    def _invoke_bridge(
        self,
        method: str,
        path: str,
        headers: dict,
        body: dict | None = None,
        qml_token: str = "qml_secret_token_256bit",
        ext_token: str = "ext_secret_token_256bit",
        expected_port: int = 41234,
    ):
        ctrl = bridge.ControlState("https://example.com", "Example")
        power = bridge.RendererPowerManager()
        handler_cls = bridge.make_handler(
            ctrl,
            power,
            qml_token=qml_token,
            ext_token=ext_token,
            expected_port=expected_port,
        )
        h = handler_cls.__new__(handler_cls)
        raw_body = json.dumps(body or {}).encode("utf-8") if method == "POST" else b""
        hdrs = dict(headers)
        if method == "POST" and "Content-Length" not in hdrs:
            hdrs["Content-Length"] = str(len(raw_body))
        h.path = path
        h.headers = hdrs
        h.rfile = io.BytesIO(raw_body)
        sent: dict = {}
        h._send_json = lambda obj, code=200: sent.update({"obj": obj, "code": code})
        if method == "GET":
            h.do_GET()
        elif method == "POST":
            h.do_POST()
        elif method == "OPTIONS":
            h.do_OPTIONS()
        return sent

    def test_sec001_rejects_missing_token_and_cors_preflight(self) -> None:
        res_otp = self._invoke_bridge("GET", "/otp", {"Host": "127.0.0.1:41234"})
        self.assertEqual(res_otp["code"], 403)
        self.assertEqual(res_otp["obj"]["error"], "missing_token")

        res_opt = self._invoke_bridge("OPTIONS", "/otp", {"Host": "127.0.0.1:41234", "Origin": "https://evil.example"})
        self.assertEqual(res_opt["code"], 403)

    def test_sec001_rejects_web_origin_and_dns_rebinding_host(self) -> None:
        res_origin = self._invoke_bridge(
            "GET",
            "/state",
            {"Host": "127.0.0.1:41234", "Origin": "https://evil.example", "X-TechWeb-Token": "qml_secret_token_256bit"},
        )
        self.assertEqual(res_origin["code"], 403)
        self.assertEqual(res_origin["obj"]["error"], "forbidden_origin")

        res_host = self._invoke_bridge(
            "GET",
            "/state",
            {"Host": "evil.rebind.example:41234", "X-TechWeb-Token": "qml_secret_token_256bit"},
        )
        self.assertEqual(res_host["code"], 403)
        self.assertEqual(res_host["obj"]["error"], "forbidden_host")

    def test_sec001_extension_token_scoped_away_from_qml_endpoints(self) -> None:
        # Extension token is allowed on /ext/state with chrome-extension:// origin
        ok_res = self._invoke_bridge(
            "POST",
            "/ext/state",
            {
                "Host": "127.0.0.1:41234",
                "Origin": "chrome-extension://abcdefghijklmnop",
                "X-TechWeb-Token": "ext_secret_token_256bit",
            },
            body={"url": "https://example.com", "title": "Example"},
        )
        self.assertEqual(ok_res["code"], 200)

        # Extension token MUST NOT access QML-only /otp, /bookmarks, /parental/switch, /open-settings
        for method, path in (
            ("GET", "/otp"),
            ("GET", "/bookmarks"),
            ("POST", "/otp/consume"),
            ("POST", "/parental/switch"),
            ("POST", "/open-settings"),
        ):
            blocked = self._invoke_bridge(
                method,
                path,
                {
                    "Host": "127.0.0.1:41234",
                    "Origin": "chrome-extension://abcdefghijklmnop",
                    "X-TechWeb-Token": "ext_secret_token_256bit",
                },
            )
            self.assertEqual(blocked["code"], 403, f"Extension token should be blocked on {method} {path}")
            self.assertEqual(blocked["obj"]["error"], "insufficient_scope")

        # QML token succeeds on /otp and /state
        qml_ok = self._invoke_bridge(
            "GET",
            "/state",
            {"Host": "127.0.0.1:41234", "X-TechWeb-Token": "qml_secret_token_256bit"},
        )
        self.assertEqual(qml_ok["code"], 200)

    def test_sec001_no_wildcard_cors_in_bridge(self) -> None:
        src = BRIDGE_PATH.read_text(encoding="utf-8")
        self.assertNotIn('"Access-Control-Allow-Origin", "*"', src)
        self.assertIn('origin.startswith("chrome-extension://")', src)

    # === SEC-002: Debian 13 (trixie) Bootstrap & Engine Security Updater ===
    def test_sec002_bootstrap_targets_debian13_trixie_and_updater_exists(self) -> None:
        boot = (ROOT / "engine" / "techweb-engine-bootstrap.sh").read_text(encoding="utf-8")
        self.assertIn('DEBIAN_SUITE="trixie"', boot)
        self.assertIn("${DEBIAN_SUITE}-security", boot)
        self.assertIn("ENGINE_SUITE", boot)

        upd_script = ROOT / "engine" / "techweb-engine-update.sh"
        self.assertTrue(upd_script.is_file())
        upd_src = upd_script.read_text(encoding="utf-8")
        self.assertIn("--only-upgrade", upd_src)
        self.assertIn('TARGET_SUITE="trixie"', upd_src)

    # === SEC-003: Site Isolation, No Silent --no-sandbox, Minimal Read-Only Mounts ===
    def test_sec003_launcher_hardening_flags_and_mounts(self) -> None:
        launch = (ROOT / "engine" / "techweb-launch.sh").read_text(encoding="utf-8")
        self.assertNotIn("SitePerProcess", launch)
        self.assertNotIn("IsolateOrigins", launch)
        self.assertIn("ALLOW_UNSAFE_NO_SANDBOX", launch)
        self.assertIn('mount -o remount,bind,ro "$ROOTFS/techweb-ext"', launch)
        self.assertNotIn("DBUS_SESSION_BUS_ADDRESS=\"unix:path=/run/techweb-rt", launch)
        self.assertNotIn('mount --bind /run/dbus', launch)
        self.assertNotIn('mount --bind /run/display', launch)
        self.assertIn('"--kiosk" "--" "${URL}"', launch)

    # === SEC-004: No Plaintext Password Storage in Chrome Extension ===
    def test_sec004_chrome_extension_never_persists_plaintext_passwords(self) -> None:
        bg = (ROOT / "chrome-extension" / "background.js").read_text(encoding="utf-8")
        popup = (ROOT / "chrome-extension" / "popup.js").read_text(encoding="utf-8")
        self.assertNotIn("importedPasswords:", bg)
        self.assertNotIn("importedPasswords:", popup)
        self.assertIn("encryptedVaultCache", bg)
        self.assertIn('chrome.storage.local.remove("importedPasswords")', bg)
        self.assertIn("chrome.storage.session.set", popup)

    # === SEC-005: Fail-Closed SHA-256, Safe Tar Extraction & Ed25519 Verification ===
    def test_sec005_fail_closed_sha256_validation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "bad.sha256"
            p.write_text("", encoding="utf-8")
            with self.assertRaises(ValueError):
                tw._verify_ota_sha256_file(p, "a" * 64)

            p.write_text("not-a-valid-sha\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                tw._verify_ota_sha256_file(p, "a" * 64)

            p.write_text("b" * 64 + "  Tech-Web.tar.gz\n", encoding="utf-8")
            with self.assertRaises(ValueError):
                tw._verify_ota_sha256_file(p, "a" * 64)

            p.write_text("a" * 64 + "  Tech-Web.tar.gz\n", encoding="utf-8")
            tw._verify_ota_sha256_file(p, "A" * 64)

    def test_sec005_safe_extract_blocks_traversal_and_symlinks(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tar_path = Path(td) / "evil.tar.gz"
            with tarfile.open(str(tar_path), "w:gz") as tf:
                info = tarfile.TarInfo("../escape.txt")
                payload = b"pwn"
                info.size = len(payload)
                tf.addfile(info, io.BytesIO(payload))
            with self.assertRaises(ValueError):
                tw._safe_extract_ota_tar(tar_path, Path(td) / "out")

    def test_sec005_ed25519_verification_roundtrip(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            priv = Path(td) / "priv.pem"
            pub = Path(td) / "pub.pem"
            data = Path(td) / "archive.tar.gz"
            sig = Path(td) / "archive.tar.gz.sig"
            data.write_bytes(b"tech-web-release-payload")

            r1 = subprocess.run(["openssl", "genpkey", "-algorithm", "ED25519", "-out", str(priv)], check=False)
            if r1.returncode != 0:
                self.skipTest("OpenSSL ED25519 keygen unavailable in this environment")
            subprocess.run(["openssl", "pkey", "-in", str(priv), "-pubout", "-out", str(pub)], check=True)
            subprocess.run(
                ["openssl", "pkeyutl", "-sign", "-inkey", str(priv), "-rawin", "-in", str(data), "-out", str(sig)],
                check=True,
            )
            self.assertTrue(tw._verify_ed25519_signature(data, sig, pub))

            # Tampered archive must fail verification
            data.write_bytes(b"tech-web-release-payload-tampered")
            self.assertFalse(tw._verify_ed25519_signature(data, sig, pub))

    # === SEC-006: Safe WebApp Shortcut Generation (Zero Shell/Desktop Injection) ===
    def test_sec006_webapp_shortcut_prevents_injection(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            orig_webapps = tw.WEBAPPS_FILE
            orig_desktop = tw.APPS_DESKTOP_DIR
            tw.WEBAPPS_FILE = Path(td) / "webapps.json"
            tw.APPS_DESKTOP_DIR = Path(td) / "applications"
            try:
                saved = tw.save_webapp('Evil "App"\nExec=id\n$(whoami)', "https://music.youtube.com/")
                self.assertTrue(saved["ok"])
                wid = saved["app"]["id"]
                res = tw.create_webapp_shortcut(wid)
                self.assertTrue(res["ok"])
                txt = Path(res["path"]).read_text(encoding="utf-8")
                exec_lines = [l for l in txt.splitlines() if l.startswith("Exec=")]
                self.assertEqual(len(exec_lines), 1)
                self.assertIn(f"--webapp-id {wid}", exec_lines[0])
                self.assertNotIn("$(whoami)", exec_lines[0])
                self.assertNotIn("--url", exec_lines[0])
                # Non-HTTP(S) URLs must be rejected
                bad = tw.save_webapp("BadApp", "file:///etc/passwd")
                self.assertFalse(bad["ok"])
            finally:
                tw.WEBAPPS_FILE = orig_webapps
                tw.APPS_DESKTOP_DIR = orig_desktop


class TestEncodedInjectionHardening(unittest.TestCase):
    """Regression tests for OWASP WSTG v4.2 Appendix D (Encoded Injection) SEC-001..SEC-008."""

    def _invoke_bridge_raw(
        self,
        method: str,
        path: str,
        headers: dict,
        raw_body: bytes = b"",
        qml_token: str = "qml_secret_token_256bit",
        ext_token: str = "ext_secret_token_256bit",
        expected_port: int = 41234,
        profile: str = "adult",
    ):
        ctrl = bridge.ControlState("https://example.com", "Example")
        ctrl.profile = profile
        power = bridge.RendererPowerManager()
        handler_cls = bridge.make_handler(
            ctrl,
            power,
            qml_token=qml_token,
            ext_token=ext_token,
            expected_port=expected_port,
        )
        h = handler_cls.__new__(handler_cls)
        hdrs = dict(headers)
        if method == "POST" and "Content-Length" not in hdrs:
            hdrs["Content-Length"] = str(len(raw_body))
        h.path = path
        h.headers = hdrs
        h.rfile = io.BytesIO(raw_body)
        sent: dict = {}
        h._send_json = lambda obj, code=200: sent.update({"obj": obj, "code": code})
        if method == "GET":
            h.do_GET()
        elif method == "POST":
            h.do_POST()
        elif method == "OPTIONS":
            h.do_OPTIONS()
        return sent, ctrl

    # === SEC-001: Launcher URL sanitization & re.sub lambda ===
    def test_enc_sec001_launcher_qml_injection_blocked(self) -> None:
        launch = (ROOT / "engine" / "techweb-launch.sh").read_text(encoding="utf-8")
        self.assertIn("lambda _m: safe_initial_url", launch)
        self.assertNotIn("re.sub(r'property string initialUrl: \"[^\"]*\"', f'property string initialUrl:", launch)
        # Verify url_guard rejects / sanitizes breakout payloads while keeping valid URLs working
        import url_guard as ug

        self.assertEqual(ug.sanitize_http_url("https://example.com/path?a=1&b=2#sec"), "https://example.com/path?a=1&b=2#sec")
        self.assertEqual(ug.sanitize_http_url("about:blank"), "")
        self.assertFalse(ug.is_dangerous_or_internal_url("about:blank", allow_about_blank=True))
        self.assertEqual(ug.sanitize_http_url("javascript://%0aalert(1)"), "")
        self.assertEqual(ug.sanitize_http_url("file:///etc/passwd"), "")
        sanitized = ug.sanitize_http_url('https://evil.example/\\" ; Qt.quit() //')
        self.assertNotIn('"', sanitized)
        self.assertNotIn("\\", sanitized)

    # === SEC-002: Parental control & encoded internal URL bypass ===
    def test_enc_sec002_blocks_encoded_internal_urls(self) -> None:
        import parental_core as pc

        for bad in (
            "chrome://settings",
            "chrome://%73ettings",
            "chrome://%2573ettings",
            "ch\trome://settings",
            "chrome:\\\\settings",
            "about:settings",
            "file:///techweb-ext/config.json",
            "file://%2Fetc%2Fpasswd",
            "javascript://%0aalert(1)",
            "data:text/html,<script>alert(1)</script>",
            "chrome-extension://abcdefghijklmnop/config.json",
            "view-source:https://example.com",
            "chrome\u202e://settings",
        ):
            self.assertTrue(pc.is_internal_bypass_url(bad), f"Expected blocked internal URL: {bad!r}")

        # Normal URLs remain allowed
        for ok_url in ("https://example.com/", "http://localhost:8080/app", "https://pl.wikipedia.org/wiki/Sailfish_OS"):
            self.assertFalse(pc.is_internal_bypass_url(ok_url), f"Normal URL must remain allowed: {ok_url!r}")

        # Bridge /navigate, /newtab, /open-app reject encoded bypasses in Child mode and dangerous schemes in Adult mode
        hdrs = {"Host": "127.0.0.1:41234", "X-TechWeb-Token": "qml_secret_token_256bit"}
        for endpoint in ("/navigate", "/newtab", "/open-app"):
            res_child, _ = self._invoke_bridge_raw(
                "POST", endpoint, hdrs, json.dumps({"url": "chrome://%2573ettings"}).encode("utf-8"), profile="child"
            )
            self.assertFalse(res_child["obj"]["ok"], f"Child {endpoint} must block encoded chrome://")
            self.assertTrue(res_child["obj"].get("blocked"), f"Child {endpoint} must set blocked=True")

            res_adult_js, _ = self._invoke_bridge_raw(
                "POST", endpoint, hdrs, json.dumps({"url": "javascript://%0aalert(1)"}).encode("utf-8"), profile="adult"
            )
            self.assertFalse(res_adult_js["obj"]["ok"], f"Adult {endpoint} must block javascript:")
            self.assertTrue(res_adult_js["obj"].get("blocked"), f"Adult {endpoint} must set blocked=True")

            res_adult_ok, _ = self._invoke_bridge_raw(
                "POST", endpoint, hdrs, json.dumps({"url": "https://example.com/ok"}).encode("utf-8"), profile="adult"
            )
            self.assertEqual(res_adult_ok["code"], 200, f"Adult {endpoint} must allow normal https:// URL")

    # === SEC-003: Strict HTTP(S) allowlist in bookmarks & search_engines ===
    def test_enc_sec003_scheme_allowlist_preserves_normal_features(self) -> None:
        import bookmarks_store as bs
        import search_engines as se

        # search_engines.normalize_url
        self.assertEqual(se.normalize_url("https://example.com/test"), "https://example.com/test")
        self.assertEqual(se.normalize_url("example.com"), "https://example.com")
        self.assertEqual(se.normalize_url("about:blank"), "about:blank")
        # Dangerous schemes fall back safely to search URL (never executed directly)
        for bad in ("javascript://%0aalert(1)", "file:///etc/passwd", "data:text/html,<h1>x</h1>", "chrome://settings"):
            norm = se.normalize_url(bad)
            self.assertTrue(norm.startswith("https://"), f"Dangerous input {bad!r} must fall back to search URL, got {norm!r}")

        # bookmarks_store rejects non-http(s) URLs while allowing normal bookmarks
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            self.assertFalse(bs.add_bookmark("Evil", "javascript://%0aalert(1)", base_dir=base)["ok"])
            self.assertFalse(bs.add_bookmark("Local", "file:///etc/passwd", base_dir=base)["ok"])
            self.assertFalse(bs.add_bookmark("Data", "data:text/html,hi", base_dir=base)["ok"])
            good = bs.add_bookmark("Sailfish\u202e OS", "https://sailfishos.org/", base_dir=base)
            self.assertTrue(good["ok"])
            self.assertNotIn("\u202e", good["bookmark"]["title"])

    # === SEC-004: QML Text.PlainText against RichText / HTML injection ===
    def test_enc_sec004_qml_files_enforce_plain_text(self) -> None:
        for rel in (
            "engine/techweb-compositor.qml",
            "techapps-settings/plugin/TechWebAuditPage.qml",
            "qml/pages/BookmarksVaultPage.qml",
            "qml/pages/MainPage.qml",
            "qml/pages/WebAppsPage.qml",
            "qml/pages/UpdatePage.qml",
        ):
            src = (ROOT / rel).read_text(encoding="utf-8")
            self.assertIn("textFormat: Text.PlainText", src, f"{rel} must enforce textFormat: Text.PlainText")

    # === SEC-005: JSON-LD / Google Calendar sanitization & validation ===
    def test_enc_sec005_calendar_sanitization(self) -> None:
        # Invalid date must fail gracefully (not produce malformed ISO timestamps)
        self.assertEqual(bridge._gcal_stamp_to_iso("20269999T999999Z"), ("", False))
        self.assertEqual(bridge._gcal_stamp_to_iso("20270115T143000Z"), ("2027-01-15T14:30:00Z", False))

        # Non-Google-Calendar host query parameters & sourceRef are rejected/ignored
        evil_gcal = bridge.parse_google_calendar_url("https://evil.example/calendar/render?action=TEMPLATE&text=Hi&dates=20270115T100000Z/20270115T110000Z")
        self.assertEqual(evil_gcal["title"], "Web Event")
        self.assertEqual(evil_gcal["sourceRef"]["url"], "")
        self.assertNotIn("startIso", evil_gcal)
        # Legitimate Google Calendar link works and strips HTML/BiDi
        gcal = bridge.parse_google_calendar_url(
            "https://calendar.google.com/calendar/render?action=TEMPLATE&text=%3Cb%3ESpotkanie%3C/b%3E&dates=20270115T100000Z/20270115T110000Z&details=%3Ca%20href=x%3EInfo%3C/a%3E"
        )
        self.assertEqual(gcal["title"], "Spotkanie")
        self.assertEqual(gcal["description"], "Info")

        # JSON-LD event with dangerous URL drops unsafe sourceRef.url and strips HTML/BiDi
        draft = bridge.build_web_calendar_draft(
            {
                "url": "https://events.example.com/concert",
                "detectedEvent": {
                    "title": "<b>Koncert\u202e</b>",
                    "startIso": "2027-05-01T18:00:00",
                    "location": "<i>Warszawa</i>",
                    "url": "javascript:alert(1)",
                },
            }
        )
        self.assertEqual(draft["title"], "Koncert")
        self.assertEqual(draft["location"], "Warszawa")
        self.assertEqual(draft["sourceRef"]["url"], "https://events.example.com/concert")

    # === SEC-006: TikTok URL parser structural validation ===
    def test_enc_sec006_tiktok_parsers_use_structural_url_checks(self) -> None:
        bg = (ROOT / "engine" / "techweb-control-ext" / "background.js").read_text(encoding="utf-8")
        ps = (ROOT / "engine" / "techweb-control-ext" / "page-sensors.js").read_text(encoding="utf-8")
        ct = (ROOT / "engine" / "techweb-control-ext" / "content.js").read_text(encoding="utf-8")
        self.assertIn("new URL(s)", bg)
        self.assertIn("NativeURL", ps)
        self.assertIn("function isTrapHref", ct)
        self.assertNotIn("APP_TRAP_RE", ct)

    # === SEC-007: Bridge strict UTF-8, Host, Origin, nosniff & IDNA parental visit ===
    def test_enc_sec007_bridge_utf8_origin_host_and_idna_visit(self) -> None:
        import parental_core as pc

        # Overlong / invalid UTF-8 rejected with 400
        res_utf8, _ = self._invoke_bridge_raw(
            "POST",
            "/navigate",
            {"Host": "127.0.0.1:41234", "X-TechWeb-Token": "qml_secret_token_256bit"},
            b'{"url":"https://example.com/\xc0\xaf"}',
        )
        self.assertEqual(res_utf8["code"], 400)
        self.assertEqual(res_utf8["obj"]["error"], "invalid_utf8")

        # Malformed chrome-extension Origin rejected
        res_orig, _ = self._invoke_bridge_raw(
            "POST",
            "/ext/state",
            {
                "Host": "127.0.0.1:41234",
                "Origin": "chrome-extension://not-valid-id/evil",
                "X-TechWeb-Token": "ext_secret_token_256bit",
            },
            b'{"url":"https://example.com"}',
        )
        self.assertEqual(res_orig["code"], 403)
        self.assertEqual(res_orig["obj"]["error"], "forbidden_origin")

        # Missing Host rejected when expected_port is set
        res_nohost, _ = self._invoke_bridge_raw(
            "GET",
            "/state",
            {"X-TechWeb-Token": "qml_secret_token_256bit"},
        )
        self.assertEqual(res_nohost["code"], 403)
        self.assertEqual(res_nohost["obj"]["error"], "forbidden_host")

        # record_visit must handle malformed URLs without UnboundLocalError and normalize IDNA hosts
        with tempfile.TemporaryDirectory() as td:
            base = Path(td)
            setup = pc.complete_initial_setup("child", pin="246810", base_dir=base)
            self.assertTrue(setup["ok"])
            r_bad = pc.record_visit("http://[bad-ipv6", "Bad\u202eTitle", base_dir=base)
            self.assertTrue(r_bad["ok"])
            r_ok = pc.record_visit("https://%65xample.com/page", "Safe\u202eTitle", base_dir=base)
            self.assertTrue(r_ok["ok"])
            self.assertTrue(r_ok["logged"])
            rep = pc.get_audit_report("246810", base_dir=base)
            self.assertTrue(rep["ok"])
            domains = [e["domain"] for e in rep["visits"]]
            self.assertIn("example.com", domains)
            for e in rep["visits"]:
                self.assertNotIn("\u202e", e.get("title", ""))

    # === SEC-008: Netscape HTML & CSV import hardening ===
    def test_enc_sec008_netscape_and_csv_import_hardening(self) -> None:
        # Netscape parser rejects javascript: and accepts uppercase HTTPS://
        parser = bridge._NetscapeBookmarkParser()
        parser.feed(
            '<DT><A HREF="javascript://%0aalert(1)">Evil</A>'
            '<DT><A HREF="HTTPS://Example.COM/docs">Docs</A>'
        )
        urls = [b["url"] for b in parser.items]
        self.assertEqual(len(urls), 1)
        self.assertEqual(urls[0].lower(), "https://example.com/docs")

        # CSV password import rejects paths outside allowed directories even when vault is unlocked
        orig_pw = tw._UNLOCKED_PASSWORD
        tw._UNLOCKED_PASSWORD = "test-master-password"
        try:
            res_outside = tw.import_chrome_passwords_csv("/etc/passwd")
            self.assertFalse(res_outside["ok"])
            self.assertIn("outside allowed", res_outside["error"])
        finally:
            tw._UNLOCKED_PASSWORD = orig_pw


if __name__ == "__main__":
    unittest.main()
