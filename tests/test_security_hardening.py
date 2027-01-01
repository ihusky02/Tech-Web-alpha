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


if __name__ == "__main__":
    unittest.main()
