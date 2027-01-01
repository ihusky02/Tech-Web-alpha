#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Unit tests for the 3-dots quick menu (Historia, Zakładki, Hasła, Import/Eksport),
Chromium history reading, Netscape HTML bookmark import/export, password CSV export,
and SEC-001 / Child-profile access guards.
"""

from __future__ import annotations

import importlib.util
import io
import json
import os
import sqlite3
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent
BRIDGE_PATH = ROOT / "engine" / "techweb-control-bridge.py"
COMPOSITOR_PATH = ROOT / "engine" / "techweb-compositor.qml"
BACKEND_PATH = ROOT / "python" / "techweb_backend.py"
BM_STORE_PATH = ROOT / "python" / "bookmarks_store.py"


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


class QuickMenuAndDataIOTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.bridge = _load_module("techweb_control_bridge_qm_test", BRIDGE_PATH)
        cls.bm_store = _load_module("techweb_bm_store_qm_test", BM_STORE_PATH)
        sys.path.insert(0, str(ROOT / "python"))
        cls.backend = _load_module("techweb_backend_qm_test", BACKEND_PATH)

    def _invoke_bridge(self, handler_cls, method: str, path: str, headers: dict, body=None):
        raw_body = json.dumps(body).encode("utf-8") if body is not None else b""
        hdrs = dict(headers)
        if raw_body:
            hdrs["Content-Length"] = str(len(raw_body))
        h = handler_cls.__new__(handler_cls)
        h.path = path
        h.headers = hdrs
        h.rfile = io.BytesIO(raw_body)
        h.wfile = io.BytesIO()
        captured = {"code": None, "headers": {}}

        def _send_response(code, _msg=None):
            captured["code"] = code

        def _send_header(k, v):
            captured["headers"][k] = v

        h.send_response = _send_response
        h.send_header = _send_header
        h.end_headers = lambda: None
        if method == "GET":
            h.do_GET()
        else:
            h.do_POST()
        raw_out = h.wfile.getvalue().decode("utf-8", errors="replace")
        obj = json.loads(raw_out) if raw_out.strip().startswith("{") else {}
        return {"code": captured["code"], "obj": obj}

    def test_compositor_replaces_keyboard_with_3dots_and_four_menu_items(self) -> None:
        qml = COMPOSITOR_PATH.read_text(encoding="utf-8")
        # Browser bar uses 3-dots quickMenuBtn instead of the old keyboard button
        self.assertIn("id: quickMenuBtn", qml)
        self.assertIn("id: quickMenuPopup", qml)
        self.assertIn("id: historySheet", qml)
        self.assertIn("id: importExportSheet", qml)
        # All 4 required items in exact Polish labels
        for label in ('"Historia"', '"Zakładki"', '"Hasła"', '"Import/Eksport"'):
            self.assertIn(label, qml)
        # Ensure balanced braces in QML file
        self.assertEqual(qml.count("{"), qml.count("}"))

    def test_history_merge_and_sqlite_snapshot_reader(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            hist_db = Path(td) / "History"
            conn = sqlite3.connect(str(hist_db))
            conn.execute("CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT, last_visit_time INTEGER)")
            conn.execute("CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER)")
            # Chromium epoch microseconds for 2027-01-01 12:00:00 UTC
            chrome_us = (1798804800 + 11644473600) * 1_000_000
            conn.execute(
                "INSERT INTO urls (url, title, last_visit_time) VALUES (?, ?, ?)",
                ("https://sailfishos.org/", "Sailfish OS", chrome_us),
            )
            conn.execute(
                "INSERT INTO urls (url, title, last_visit_time) VALUES (?, ?, ?)",
                ("chrome://settings", "Settings", chrome_us + 1000),
            )
            conn.commit()
            conn.close()

            with mock.patch.object(self.bridge, "_chromium_history_path", return_value=hist_db):
                disk = self.bridge._read_chromium_history_entries("default", limit=50)
                self.assertEqual(len(disk), 1)
                self.assertEqual(disk[0]["url"], "https://sailfishos.org/")
                self.assertEqual(disk[0]["title"], "Sailfish OS")

                merged = self.bridge._merge_history_entries(
                    [{"url": "https://google.com", "title": "Google", "visitedAt": 1798809000}],
                    disk,
                )
                self.assertEqual(len(merged), 2)
                self.assertEqual(merged[0]["url"], "https://google.com")
                self.assertEqual(merged[1]["url"], "https://sailfishos.org/")

                self.assertTrue(self.bridge._clear_chromium_history("default"))
                self.assertEqual(self.bridge._read_chromium_history_entries("default", limit=50), [])

    def test_bookmarks_netscape_html_export_and_import_roundtrip_and_path_guard(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            data_dir = tmp / "data"
            downloads_dir = tmp / "Downloads"
            outside_file = tmp / "secret.html"
            outside_file.write_text('<A HREF="https://evil.example">Evil</A>', encoding="utf-8")

            with mock.patch.dict(os.environ, {"TECHWEB_DATA_DIR": str(data_dir)}):
                self.bm_store.create_folder("News")
                self.bm_store.add_bookmark("Example Root", "https://example.org", folder="")
                self.bm_store.add_bookmark("Example News", "https://news.example.org", folder="News")

                exp = self.bridge._export_bookmarks_netscape_html(self.bm_store, out_dir=downloads_dir)
                self.assertTrue(exp["ok"])
                self.assertGreaterEqual(exp["count"], 2)
                exported_path = Path(exp["path"])
                self.assertTrue(exported_path.is_file())
                self.assertEqual(os.stat(exported_path).st_mode & 0o777, 0o600)

                # Candidates scanner finds the exported HTML file
                cands = self.bridge._list_bookmark_import_candidates(roots=[downloads_dir])
                self.assertEqual(len(cands), 1)
                self.assertEqual(cands[0]["name"], exported_path.name)

                # Reject path outside allowed directories
                blocked = self.bridge._import_bookmarks_from_file(
                    self.bm_store, str(outside_file), allowed_roots=[downloads_dir]
                )
                self.assertFalse(blocked["ok"])
                self.assertEqual(blocked["error"], "path_outside_allowed_dirs")

            # Import into a fresh empty bookmark store and verify folders + sites restored
            fresh_dir = tmp / "fresh_data"
            with mock.patch.dict(os.environ, {"TECHWEB_DATA_DIR": str(fresh_dir)}):
                imp = self.bridge._import_bookmarks_from_file(
                    self.bm_store, str(exported_path), allowed_roots=[downloads_dir]
                )
                self.assertTrue(imp["ok"])
                self.assertEqual(imp["imported"], 2)
                urls = {b["url"] for b in imp["bookmarks"]}
                self.assertIn("https://example.org", urls)
                self.assertIn("https://news.example.org", urls)
                self.assertIn("News", imp["folderBookmarks"])

    def test_sec001_and_child_mode_guards_on_new_bridge_endpoints(self) -> None:
        ctrl = self.bridge.ControlState.__new__(self.bridge.ControlState)
        ctrl.lock = self.bridge.threading.Lock()
        ctrl.cmd_cond = self.bridge.threading.Condition(ctrl.lock)
        ctrl.ui_cond = self.bridge.threading.Condition(ctrl.lock)
        ctrl.ui_ver = 1
        ctrl.commands = []
        ctrl.state = {"ok": True, "url": "https://google.com", "title": "Google", "tabs": [], "raiseSeq": 0}
        ctrl.focus = {"ok": True, "focused": False, "placeholder": "", "isPassword": False, "seq": 0}
        ctrl._recent_history = []

        class _DummyPower:
            def wake_renderers(self, force_scan=False):
                return {"ok": True}

        class _ChildParental:
            def get_active_chromium_profile(self):
                return "child"

            def get_status(self):
                return {"ok": True, "isChild": True}

        handler_cls = self.bridge.make_handler(
            ctrl,
            _DummyPower(),
            None,
            _ChildParental(),
            None,
            qml_token="qml_tok",
            ext_token="ext_tok",
            expected_port=41234,
        )

        # SEC-001: extension token MUST be rejected on every new QML endpoint
        ext_headers = {
            "Host": "127.0.0.1:41234",
            "Origin": "chrome-extension://testext",
            "X-TechWeb-Token": "ext_tok",
        }
        for method, path in (
            ("GET", "/history"),
            ("GET", "/data/import-candidates"),
            ("POST", "/history/clear"),
            ("POST", "/data/export-bookmarks"),
            ("POST", "/data/import-bookmarks"),
        ):
            res = self._invoke_bridge(handler_cls, method, path, ext_headers)
            self.assertEqual(res["code"], 403, f"ext_token must be blocked on {method} {path}")
            self.assertEqual(res["obj"]["error"], "insufficient_scope")

        # Child profile: destructive history clear & data import/export MUST be blocked
        qml_headers = {"Host": "127.0.0.1:41234", "X-TechWeb-Token": "qml_tok"}
        for method, path in (
            ("GET", "/data/import-candidates"),
            ("POST", "/history/clear"),
            ("POST", "/data/export-bookmarks"),
            ("POST", "/data/import-bookmarks"),
        ):
            res = self._invoke_bridge(handler_cls, method, path, qml_headers, body={})
            self.assertEqual(res["code"], 403, f"Child mode must block {method} {path}")
            self.assertEqual(res["obj"]["error"], "child_mode_restricted")

    def test_backend_start_page_vault_and_password_csv_export(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            tmp = Path(td)
            flag_dir = tmp / "data"
            flag_dir.mkdir(parents=True)
            with mock.patch.object(self.backend, "USER_DATA_DIR", flag_dir), \
                 mock.patch.object(self.backend, "VAULT_FILE", flag_dir / "vault.enc.json"):
                (flag_dir / ".start_page").write_text("vault\n", encoding="utf-8")
                self.assertEqual(self.backend.consume_start_page(), "vault")
                self.assertEqual(self.backend.consume_start_page(), "")

                # Export rejected while vault is locked
                self.backend.lock_vault()
                locked_res = self.backend.export_passwords_csv(str(tmp))
                self.assertFalse(locked_res["ok"])

                # Simulate unlocked in-memory vault and verify CSV export + 0600 permissions
                with self.backend._VAULT_LOCK:
                    self.backend._UNLOCKED_PASSWORD = "TestMaster123!"
                    self.backend._UNLOCKED_PASSWORDS = [
                        {
                            "id": "pw_1",
                            "name": "GitHub",
                            "url": "https://github.com",
                            "username": "alice",
                            "password": "s3cr3t",
                            "note": "work",
                        },
                        {
                            "id": "pw_deleted",
                            "name": "Deleted",
                            "url": "https://old.example",
                            "username": "bob",
                            "password": "old",
                            "note": "",
                            "deleted": True,
                        },
                    ]
                try:
                    exp = self.backend.export_passwords_csv(str(tmp))
                    self.assertTrue(exp["ok"])
                    self.assertEqual(exp["exported"], 1)
                    csv_file = Path(exp["path"])
                    self.assertTrue(csv_file.is_file())
                    self.assertEqual(os.stat(csv_file).st_mode & 0o777, 0o600)
                    content = csv_file.read_text(encoding="utf-8")
                    self.assertIn("name,url,username,password,note", content)
                    self.assertIn("GitHub,https://github.com,alice,s3cr3t,work", content)
                    self.assertNotIn("old.example", content)
                finally:
                    self.backend.lock_vault()


if __name__ == "__main__":
    unittest.main()
