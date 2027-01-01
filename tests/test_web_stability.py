#!/usr/bin/env python3
"""Regression tests for Reddit freeze prevention and general web page stability in Tech-Web."""

import importlib.util
import tempfile
import unittest
from pathlib import Path
from unittest import mock

ROOT = Path(__file__).resolve().parent.parent


def _load_module(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, str(path))
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class WebStabilityTests(unittest.TestCase):
    def test_reddit_unblocker_is_targeted_debounced_and_non_reentrant(self):
        content_js = (ROOT / "engine" / "techweb-control-ext" / "content.js").read_text(encoding="utf-8")
        mobile_css = (ROOT / "engine" / "techweb-control-ext" / "mobile-unblock.css").read_text(encoding="utf-8")

        # Never walk the entire DOM/Shadow DOM with querySelectorAll("*")
        self.assertNotIn('querySelectorAll("*")', content_js)
        self.assertNotIn("querySelectorAll('*')", content_js)
        # Never observe style/class/open attributes across subtree on Reddit (caused self-trigger freeze loop)
        self.assertNotIn('attributeFilter: ["open", "style", "class"]', content_js)
        # Uses targeted selector list, Shadow DOM text check, Top-Layer dialog close, backdrop tap dismiss, and pagehide cleanup
        self.assertIn("REDDIT_XPROMO_SELECTOR", content_js)
        self.assertIn("scheduleRedditUnblock", content_js)
        self.assertIn("closeTopLayerDialogsIn", content_js)
        self.assertIn("handleRedditBackdropTap", content_js)
        self.assertIn("scroll-is-blocked", content_js)
        self.assertIn("rpl-scroll-lock", content_js)
        self.assertIn("redditObserver.takeRecords()", content_js)
        self.assertIn("redditObserver.disconnect()", content_js)

        # Do not force unconditional html, body { overflow: auto; position: static } scroll-container conflict
        self.assertNotIn("html, body {\n  overflow: auto !important;", mobile_css)
        self.assertIn("body.scroll-disabled", mobile_css)
        self.assertIn("body.scroll-is-blocked", mobile_css)
        self.assertIn("app-upsell-blocking-bottom-sheet", mobile_css)
        self.assertIn("xpromo-new-app-selector", mobile_css)

    def test_content_script_preserves_compositor_scrolling_and_bfcache(self):
        content_js = (ROOT / "engine" / "techweb-control-ext" / "content.js").read_text(encoding="utf-8")

        # Non-passive touchend on document stalls compositor-thread scrolling on all websites
        self.assertNotIn("passive: false", content_js)
        # Keepalive port disconnects cleanly on pagehide so Chromium BFCache stays active
        self.assertIn('window.addEventListener("pagehide", disconnectPort)', content_js)
        self.assertIn("requestIdleCallback", content_js)

    def test_background_sw_avoids_duplicate_sensors_and_poll_hangs(self):
        bg_js = (ROOT / "engine" / "techweb-control-ext" / "background.js").read_text(encoding="utf-8")

        # page-sensors.js is already declared statically in manifest.json
        self.assertNotIn("chrome.scripting.registerContentScripts(", bg_js)
        # Long-poll has AbortController timeout so bridge stalls cannot freeze command delivery
        self.assertIn("new AbortController()", bg_js)
        self.assertIn("schedulePushTabsState", bg_js)
        self.assertIn("lastZoomKeyByTab.delete(tabId)", bg_js)

    def test_launcher_chromium_flags_shm_and_log_rotation(self):
        launch_sh = (ROOT / "engine" / "techweb-launch.sh").read_text(encoding="utf-8")

        # Avoid single-main-thread tab coupling across same-site tabs
        self.assertNotIn('"--process-per-site"', launch_sh)
        # Cap raster threads dynamically and bound media cache
        self.assertIn("--num-raster-threads=${RASTER_THREADS:-2}", launch_sh)
        self.assertIn("--media-cache-size=33554432", launch_sh)
        self.assertIn('AUTOPLAY_POLICY="document-user-activation-required"', launch_sh)

        # Video autoplay blocker in MAIN world exempts only Facebook & TikTok
        sensors_js = (ROOT / "engine" / "techweb-control-ext" / "page-sensors.js").read_text(encoding="utf-8")
        self.assertIn("installVideoAutoplayBlocker", sensors_js)
        self.assertIn("facebook\\.com|fb\\.com|fb\\.watch|tiktok\\.com", sensors_js)
        self.assertIn("Autoplay blocked by Tech-Web", sensors_js)
        # Verify /dev/shm size (not only writability) before enabling shm
        self.assertIn('os.statvfs("/dev/shm")', launch_sh)
        self.assertIn("DISABLE_DEV_SHM", launch_sh)
        # Rotate engine_last.log, silence Qt bearer debug spam, set Fontconfig env, and reset crash exit flags
        self.assertIn("engine_prev.log", launch_sh)
        self.assertIn('QT_LOGGING_RULES="*.debug=false"', launch_sh)
        self.assertIn("FONTCONFIG_FILE=/etc/fonts/fonts.conf", launch_sh)
        self.assertIn('prof["exit_type"] = "Normal"', launch_sh)
        self.assertIn('prof["exited_cleanly"] = True', launch_sh)

    def test_compositor_subsurface_reentrancy_guard(self):
        comp_qml = (ROOT / "engine" / "techweb-compositor.qml").read_text(encoding="utf-8")
        self.assertIn("property bool _fixingSubsurfaces: false", comp_qml)
        self.assertIn("if (_fixingSubsurfaces || !compositor || !surfaceContainer) return", comp_qml)
        self.assertIn("if (compositor && compositor.activeShellItem === shellItem)", comp_qml)

    def test_power_manager_wake_skips_proc_scan_when_no_frozen_pids(self):
        bridge = _load_module("techweb_bridge_stability", ROOT / "engine" / "techweb-control-bridge.py")
        pm = bridge.RendererPowerManager()
        with mock.patch.object(pm, "_collect_techweb_tree") as mock_scan:
            res = pm.wake_renderers()
            self.assertEqual(res, {"ok": True, "resumedCount": 0})
            mock_scan.assert_not_called()

    def test_backend_log_tail_reads_only_tail_of_large_log(self):
        backend = _load_module("techweb_backend_stability", ROOT / "python" / "techweb_backend.py")
        with tempfile.TemporaryDirectory() as tmp:
            tmp_dir = Path(tmp)
            log_file = tmp_dir / "engine_last.log"
            # Write > 100 KB of log lines and verify tail returns only the end accurately
            lines = [f"line-{i:05d} " + ("x" * 60) for i in range(2000)]
            log_file.write_text("\n".join(lines) + "\n", encoding="utf-8")
            with mock.patch.object(backend, "USER_DATA_DIR", tmp_dir):
                tail = backend.get_engine_log_tail(max_lines=10)
            tail_lines = tail.splitlines()
            self.assertEqual(len(tail_lines), 10)
            self.assertTrue(tail_lines[-1].startswith("line-01999 "))


if __name__ == "__main__":
    unittest.main()
