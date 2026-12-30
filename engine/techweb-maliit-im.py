#!/usr/bin/env python3
# Native Sailfish OS Maliit (jolla-keyboard) P2P D-Bus client for Tech-Web, forwarding
# preedit/commit diffs, special keys, and keyboard geometry to the Wayland shell and Chromium.
"""techweb-maliit-im.py - Native Sailfish OS Maliit (jolla-keyboard) P2P D-Bus client.

Connects directly to Sailfish OS's running maliit-server P2P D-Bus socket
(`org.maliit.server` -> `org.maliit.Server.Address.address`) so Tech-Web's
Qt 5.15 Wayland compositor and Chromium web forms use the 100% native
Sailfish OS Jolla keyboard (with Polish predictions, swipe, layouts, emoji,
and exact height tracking via `updateInputMethodArea`).
"""

from __future__ import annotations

import os
import threading
from typing import Any, Callable, Dict, Optional, Tuple


# === Maliit Protocol Constants & Preedit Diffing ===
# Maps Maliit content types and Qt key codes, and computes minimal backspace/insert diffs
# when transforming active preedit strings or committing final text.
# Maliit contentType enum values (from maliit/namespace.h)
CONTENT_FREE_TEXT = 0
CONTENT_NUMBER = 1
CONTENT_PHONE = 2
CONTENT_EMAIL = 3
CONTENT_URL = 4

# Qt::Key constants sent by Maliit keyEvent()
QT_KEY_ESCAPE = 0x01000000
QT_KEY_TAB = 0x01000001
QT_KEY_BACKSPACE = 0x01000003
QT_KEY_RETURN = 0x01000004
QT_KEY_ENTER = 0x01000005
QEVENT_KEY_PRESS = 6


def compute_preedit_diff(prev_text: str, next_text: str) -> Tuple[int, str]:
    """Return (backspaces, insert_text) to transform prev_text into next_text cleanly."""
    prev = str(prev_text or "")
    nxt = str(next_text or "")
    common = 0
    limit = min(len(prev), len(nxt))
    while common < limit and prev[common] == nxt[common]:
        common += 1
    backspaces = len(prev) - common
    insert = nxt[common:]
    return (backspaces, insert)


def compute_commit_diff(prev_preedit: str, commit_text: str, replace_len: int = 0) -> Tuple[int, str]:
    """Return (backspaces, insert_text) when Maliit commits text over active preedit."""
    extra_del = max(0, int(replace_len or 0))
    if extra_del > 0:
        return (len(prev_preedit or "") + extra_del, str(commit_text or ""))
    return compute_preedit_diff(prev_preedit or "", str(commit_text or ""))


# === Native Maliit P2P D-Bus Bridge ===
# Runs a background GLib main loop exporting the MeeGo input context D-Bus object so
# maliit-server can deliver key events, commits, preedits, and input-method area updates.
class SailfishMaliitBridge:
    """Thread-safe native Sailfish OS Maliit keyboard bridge."""

    def __init__(
        self,
        on_text: Callable[[int, str], None],
        on_key: Callable[[str], None],
        on_area: Callable[[int, int, int, int], None],
        on_hide: Callable[[], None],
    ) -> None:
        self._on_text = on_text
        self._on_key = on_key
        self._on_area = on_area
        self._on_hide = on_hide

        self._lock = threading.Lock()
        self._preedit = ""
        self._available = False
        self._visible = False
        self._area = (0, 0, 0, 0)
        self._mode = "text"
        self._active_target = "none"  # "qml" | "web" | "none"

        self._glib = None
        self._dbus = None
        self._loop = None
        self._conn = None
        self._ctx_obj = None
        self._srv = None
        self._ready_ev = threading.Event()

        self._thread = threading.Thread(target=self._run_loop, name="techweb-maliit", daemon=True)
        self._thread.start()
        self._ready_ev.wait(timeout=1.5)

    @property
    def available(self) -> bool:
        with self._lock:
            return self._available

    @property
    def active_target(self) -> str:
        with self._lock:
            return self._active_target

    def get_status(self) -> Dict[str, Any]:
        with self._lock:
            x, y, w, h = self._area
            return {
                "available": self._available,
                "visible": self._visible,
                "x": x,
                "y": y,
                "width": w,
                "height": h,
                "target": self._active_target,
                "mode": self._mode,
            }

    def _resolve_maliit_address(self, dbus_mod: Any) -> str:
        try:
            bus = dbus_mod.SessionBus()
            addr_obj = bus.get_object("org.maliit.server", "/org/maliit/server/address")
            props = dbus_mod.Interface(addr_obj, "org.freedesktop.DBus.Properties")
            addr = str(props.Get("org.maliit.Server.Address", "address") or "").strip()
            if addr:
                return addr
        except Exception:
            pass
        rt = os.environ.get("XDG_RUNTIME_DIR") or f"/run/user/{os.getuid()}"
        sock = os.path.join(rt, "maliit-server", "dbus-socket")
        if os.path.exists(sock):
            return f"unix:path={sock}"
        return ""

    def _connect_locked_in_loop(self) -> bool:
        if self._srv is not None:
            return True
        dbus = self._dbus
        if dbus is None:
            return False
        addr = self._resolve_maliit_address(dbus)
        if not addr:
            return False
        try:
            import dbus.service  # type: ignore

            conn = dbus.connection.Connection(addr)
            bridge = self

            class _InputContextObj(dbus.service.Object):
                def __init__(self, c: Any) -> None:
                    super().__init__(c, "/com/meego/inputmethod/inputcontext")

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="", out_signature="")
                def activationLostEvent(self) -> None:
                    bridge._handle_im_hide(notify_ui=False)

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="", out_signature="")
                def imInitiatedHide(self) -> None:
                    bridge._handle_im_hide(notify_ui=True)

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="siii", out_signature="")
                def commitString(self, s: str, rep_start: int, rep_len: int, cur: int) -> None:
                    bridge._handle_commit(str(s), int(rep_len))

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="sa(iii)iii", out_signature="")
                def updatePreedit(self, s: str, fmts: Any, rep_start: int, rep_len: int, cur: int) -> None:
                    bridge._handle_preedit(str(s))

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="iiisbiy", out_signature="")
                def keyEvent(
                    self,
                    ktype: int,
                    key: int,
                    mods: int,
                    text: str,
                    autorep: bool,
                    count: int,
                    req: int,
                ) -> None:
                    bridge._handle_key_event(int(ktype), int(key), str(text))

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="iiii", out_signature="")
                def updateInputMethodArea(self, x: int, y: int, w: int, h: int) -> None:
                    bridge._handle_area(int(x), int(y), int(w), int(h))

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="", out_signature="biiii")
                def preeditRectangle(self) -> Tuple[bool, int, int, int, int]:
                    return (False, 0, 0, 0, 0)

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="", out_signature="bs")
                def selection(self) -> Tuple[bool, str]:
                    return (False, "")

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="b", out_signature="")
                def setGlobalCorrectionEnabled(self, v: bool) -> None:
                    return

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="b", out_signature="")
                def setRedirectKeys(self, v: bool) -> None:
                    return

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="b", out_signature="")
                def setDetectableAutoRepeat(self, v: bool) -> None:
                    return

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="ii", out_signature="")
                def setSelection(self, start: int, length: int) -> None:
                    return

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="s", out_signature="")
                def setLanguage(self, lang: str) -> None:
                    return

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="isssv", out_signature="")
                def notifyExtendedAttributeChanged(self, aid: int, target: str, item: str, attr: str, val: Any) -> None:
                    return

                @dbus.service.method("com.meego.inputmethod.inputcontext1", in_signature="a(sssia(ssibva{sv}))", out_signature="")
                def pluginSettingsLoaded(self, settings: Any) -> None:
                    return

            ctx_obj = _InputContextObj(conn)
            self._conn = conn
            self._ctx_obj = ctx_obj
            self._srv = conn
            with self._lock:
                self._available = True
            return True
        except Exception:
            self._conn = None
            self._ctx_obj = None
            self._srv = None
            with self._lock:
                self._available = False
            return False

    def _run_loop(self) -> None:
        try:
            import dbus  # type: ignore
            import dbus.mainloop.glib  # type: ignore
            from gi.repository import GLib  # type: ignore
        except Exception:
            self._ready_ev.set()
            return

        try:
            dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
            self._dbus = dbus
            self._glib = GLib
            self._loop = GLib.MainLoop()
            self._connect_locked_in_loop()
            self._ready_ev.set()
            self._loop.run()
        except Exception:
            self._ready_ev.set()

    def _handle_commit(self, text: str, replace_len: int) -> None:
        with self._lock:
            prev = self._preedit
            self._preedit = ""
        bs, ins = compute_commit_diff(prev, text, replace_len=replace_len)
        if bs > 0 or ins:
            try:
                self._on_text(bs, ins)
            except Exception:
                pass

    def _handle_preedit(self, text: str) -> None:
        with self._lock:
            prev = self._preedit
            self._preedit = text
        bs, ins = compute_preedit_diff(prev, text)
        if bs > 0 or ins:
            try:
                self._on_text(bs, ins)
            except Exception:
                pass

    def _handle_key_event(self, key_type: int, key_code: int, text: str) -> None:
        if key_type != QEVENT_KEY_PRESS:
            return
        if key_code == QT_KEY_BACKSPACE:
            with self._lock:
                if self._preedit:
                    self._preedit = self._preedit[:-1]
            self._on_key("Backspace")
        elif key_code in (QT_KEY_RETURN, QT_KEY_ENTER):
            with self._lock:
                self._preedit = ""
            self._on_key("Enter")
        elif key_code == QT_KEY_TAB:
            with self._lock:
                self._preedit = ""
            self._on_key("Tab")
        elif key_code == QT_KEY_ESCAPE:
            self._handle_im_hide(notify_ui=True)
        elif text and text not in ("\r", "\n", "\b", "\x7f"):
            with self._lock:
                self._preedit = ""
            self._on_text(0, text)

    def _handle_area(self, x: int, y: int, w: int, h: int) -> None:
        with self._lock:
            self._area = (x, y, w, h)
            self._visible = h > 0
        try:
            self._on_area(x, y, w, h)
        except Exception:
            pass

    def _handle_im_hide(self, notify_ui: bool) -> None:
        with self._lock:
            self._preedit = ""
            self._visible = False
            self._area = (0, 0, 0, 0)
            self._active_target = "none"
        try:
            self._on_area(0, 0, 0, 0)
        except Exception:
            pass
        if notify_ui:
            try:
                self._on_hide()
            except Exception:
                pass

    def show(
        self,
        target: str = "qml",
        mode: str = "text",
        surrounding_text: str = "",
        cursor_pos: Optional[int] = None,
    ) -> Dict[str, Any]:
        """Activate and display the native Sailfish OS Maliit keyboard."""
        if self._glib is None or self._dbus is None:
            return {"ok": False, "available": False}
        clean_target = "web" if target == "web" else "qml"
        clean_mode = mode if mode in ("url", "text", "password", "web") else "text"
        s_txt = str(surrounding_text or "")
        c_pos = len(s_txt) if cursor_pos is None else max(0, min(len(s_txt), int(cursor_pos)))

        def _do_show() -> bool:
            if not self._connect_locked_in_loop() or self._srv is None:
                return False
            dbus = self._dbus
            with self._lock:
                self._preedit = ""
                self._active_target = clean_target
                self._mode = clean_mode
            is_url = clean_mode == "url"
            is_pw = clean_mode == "password"
            content_type = CONTENT_URL if is_url else CONTENT_FREE_TEXT
            # Disable preedit prediction for URL and password fields for crisp exact input;
            # keep full Sailfish OS Polish predictions enabled for normal text & search fields!
            prediction = not (is_url or is_pw)
            info = dbus.Dictionary({
                "focusState": dbus.Boolean(True),
                "contentType": dbus.Int32(content_type),
                "predictionEnabled": dbus.Boolean(prediction),
                "autocapitalizationEnabled": dbus.Boolean(False),
                "hiddenText": dbus.Boolean(is_pw),
                "surroundingText": dbus.String(s_txt),
                "cursorPosition": dbus.Int32(c_pos),
                "anchorPosition": dbus.Int32(c_pos),
                "enterKeyEnabled": dbus.Boolean(True),
                "enterKeyHighlighted": dbus.Boolean(True),
            }, signature="sv")
            noop = lambda *a: None
            uisrv_path = "/com/meego/inputmethod/uiserver1"
            uisrv_iface = "com.meego.inputmethod.uiserver1"
            try:
                self._conn.call_async(None, uisrv_path, uisrv_iface, "activateContext", "", (), noop, self._on_rpc_error, timeout=2.0)
                self._conn.call_async(None, uisrv_path, uisrv_iface, "reset", "", (), noop, noop, timeout=2.0)
                self._conn.call_async(None, uisrv_path, uisrv_iface, "updateWidgetInformation", "a{sv}b", (info, dbus.Boolean(True)), noop, self._on_rpc_error, timeout=2.0)
                self._conn.call_async(None, uisrv_path, uisrv_iface, "showInputMethod", "", (), noop, self._on_rpc_error, timeout=2.0)
            except Exception:
                self._srv = None
            return False

        self._glib.idle_add(_do_show)
        return {"ok": True, "available": self.available, "target": clean_target, "mode": clean_mode}

    def hide(self) -> Dict[str, Any]:
        """Hide the native Sailfish OS Maliit keyboard."""
        with self._lock:
            self._preedit = ""
            self._visible = False
            self._active_target = "none"
        if self._glib is None or self._dbus is None:
            return {"ok": True, "available": False}

        def _do_hide() -> bool:
            if self._conn is None or self._srv is None:
                return False
            dbus = self._dbus
            noop = lambda *a: None
            uisrv_path = "/com/meego/inputmethod/uiserver1"
            uisrv_iface = "com.meego.inputmethod.uiserver1"
            try:
                info = dbus.Dictionary({"focusState": dbus.Boolean(False)}, signature="sv")
                self._conn.call_async(None, uisrv_path, uisrv_iface, "updateWidgetInformation", "a{sv}b", (info, dbus.Boolean(True)), noop, noop, timeout=2.0)
                self._conn.call_async(None, uisrv_path, uisrv_iface, "reset", "", (), noop, noop, timeout=2.0)
                self._conn.call_async(None, uisrv_path, uisrv_iface, "hideInputMethod", "", (), noop, noop, timeout=2.0)
            except Exception:
                self._srv = None
            return False

        self._glib.idle_add(_do_hide)
        return {"ok": True, "available": self.available}

    def _on_rpc_error(self, _err: Any) -> None:
        # Force clean reconnect on next show() if maliit-server restarted
        self._srv = None

    def close(self) -> None:
        try:
            self.hide()
        except Exception:
            pass
        try:
            if self._loop is not None:
                self._glib.idle_add(self._loop.quit)
        except Exception:
            pass
