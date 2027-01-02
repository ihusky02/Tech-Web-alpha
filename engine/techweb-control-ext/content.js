/* SPDX-License-Identifier: GPL-3.0-or-later */
// Content script injected into pages by Tech-Web's control extension.
// Handles Maliit focus/text/OTP input, two-finger swipe navigation, ad-close reliability,
// Sailfish sensor relay, calendar event detection, long-press actions, and TikTok web helpers.
(function () {
  if (window.__techWebContentLoaded) return;
  window.__techWebContentLoaded = true;

  // === Editable Field Focus Tracking & Keepalive Port ===
  // Tracks focused inputs (including shadow DOM), reports state to the service worker, and keeps the SW alive.
  const NON_TEXT_TYPES = {
    button: 1, submit: 1, reset: 1, checkbox: 1, radio: 1,
    file: 1, hidden: 1, image: 1, range: 1, color: 1
  };

  let lastFocusedEl = null;
  let lastStateKey = "";

  function deepActiveElement() {
    let el = document.activeElement;
    while (el && el.shadowRoot && el.shadowRoot.activeElement) {
      el = el.shadowRoot.activeElement;
    }
    return el;
  }

  function isEditable(el) {
    if (!el || !el.tagName) return false;
    const tag = el.tagName.toUpperCase();
    if (tag === "TEXTAREA") return !el.readOnly && !el.disabled;
    if (tag === "INPUT") {
      const tp = (el.type || "text").toLowerCase();
      return !NON_TEXT_TYPES[tp] && !el.readOnly && !el.disabled;
    }
    return !!el.isContentEditable;
  }

  function reportFocus() {
    const el = deepActiveElement();
    const ed = isEditable(el);
    if (ed) lastFocusedEl = el;
    const placeholder = ed ? String(el.placeholder || el.getAttribute("aria-label") || "").slice(0, 60) : "";
    const isPassword = ed && el.tagName.toUpperCase() === "INPUT" && (el.type || "").toLowerCase() === "password";
    const key = (ed ? "1" : "0") + "|" + placeholder + "|" + (isPassword ? "1" : "0");
    if (key === lastStateKey) return;
    lastStateKey = key;
    try {
      chrome.runtime.sendMessage({
        type: "focus",
        focused: ed,
        placeholder: placeholder,
        isPassword: isPassword
      }).catch(() => {});
    } catch (e) {
      // Extension context may be reloading
    }
  }

  let focusTimer = null;
  function scheduleReportFocus(delayMs) {
    if (focusTimer !== null) clearTimeout(focusTimer);
    focusTimer = setTimeout(() => {
      focusTimer = null;
      reportFocus();
    }, delayMs);
  }

  window.addEventListener("focusin", () => scheduleReportFocus(20), { capture: true, passive: true });
  window.addEventListener("focusout", () => scheduleReportFocus(60), { capture: true, passive: true });
  window.addEventListener("click", () => scheduleReportFocus(60), { capture: true, passive: true });
  window.addEventListener("touchend", () => scheduleReportFocus(80), { capture: true, passive: true });

  // Keep MV3 service worker responsive while a visible top-level tab is open,
  // while disconnecting cleanly on pagehide so Chromium BFCache stays enabled.
  (function initKeepAlivePort() {
    if (window !== window.top) return;
    let port = null;
    let reconnectTimer = null;

    function clearReconnect() {
      if (reconnectTimer !== null) {
        clearTimeout(reconnectTimer);
        reconnectTimer = null;
      }
    }

    function disconnectPort() {
      clearReconnect();
      if (port) {
        try { port.disconnect(); } catch (e) {}
        port = null;
      }
    }

    function connectPort() {
      clearReconnect();
      if (port || document.hidden) return;
      try {
        const p = chrome.runtime.connect({ name: "techweb-keepalive" });
        port = p;
        p.onDisconnect.addListener(() => {
          if (port === p) port = null;
          if (!document.hidden) {
            clearReconnect();
            reconnectTimer = setTimeout(connectPort, 2000);
          }
        });
      } catch (e) {
        if (!document.hidden) {
          reconnectTimer = setTimeout(connectPort, 4000);
        }
      }
    }

    document.addEventListener("visibilitychange", () => {
      if (document.hidden) disconnectPort();
      else connectPort();
    });
    window.addEventListener("pagehide", disconnectPort);
    window.addEventListener("pageshow", () => connectPort());
    connectPort();
  })();

  // === Synthetic Text Insertion, Submit, Backspace & OTP Autofill ===
  // Applies Maliit keyboard edits, form submission fallbacks, Tab navigation, and 4-8 digit SMS OTP fills.
  function setNativeValue(el, val) {
    const proto = el.tagName === "TEXTAREA" ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
    const desc = Object.getOwnPropertyDescriptor(proto, "value");
    if (desc && typeof desc.set === "function") {
      desc.set.call(el, val);
    } else {
      el.value = val;
    }
  }

  function insertTextInto(el, text) {
    if (!el) return;
    try { el.focus(); } catch (e) {}
    const isInput = el.tagName === "INPUT" || el.tagName === "TEXTAREA";
    const before = isInput ? el.value : null;
    let inserted = false;
    try {
      inserted = document.execCommand("insertText", false, text);
    } catch (e) {
      inserted = false;
    }
    if (isInput && (!inserted || el.value === before)) {
      const start = typeof el.selectionStart === "number" ? el.selectionStart : el.value.length;
      const end = typeof el.selectionEnd === "number" ? el.selectionEnd : el.value.length;
      const next = el.value.slice(0, start) + text + el.value.slice(end);
      setNativeValue(el, next);
      try {
        el.setSelectionRange(start + text.length, start + text.length);
      } catch (e) {}
      try {
        el.dispatchEvent(new InputEvent("input", {
          bubbles: true,
          composed: true,
          data: text,
          inputType: "insertText"
        }));
      } catch (e) {
        el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
      }
      el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
    }
  }

  function isSearchLikeTextarea(el) {
    if (!el || el.tagName !== "TEXTAREA") return false;
    const role = (el.getAttribute("role") || "").toLowerCase();
    const ekh = (el.getAttribute("enterkeyhint") || "").toLowerCase();
    const name = (el.name || "").toLowerCase();
    const typeAttr = (el.getAttribute("type") || "").toLowerCase();
    if (role === "combobox" || role === "searchbox" || ekh === "search" || ekh === "go" || ekh === "send" || typeAttr === "search") {
      return true;
    }
    if (name === "q" || name === "query" || name === "search") return true;
    const form = el.form || (el.closest ? el.closest("form") : null);
    if (form && ((form.getAttribute("role") || "").toLowerCase() === "search" || /\/search\b/i.test(form.getAttribute("action") || ""))) {
      return true;
    }
    return false;
  }

  function findSubmitButton(root) {
    const scope = root || document;
    const candidates = scope.querySelectorAll(
      "#identifierNext button, #passwordNext button, button[type='submit'], input[type='submit'], button[aria-label*='Szukaj' i], button[aria-label*='Search' i]"
    );
    for (let i = 0; i < candidates.length; i++) {
      const btn = candidates[i];
      if (!btn || btn.disabled) continue;
      if ((btn.getAttribute("role") || "").toLowerCase() === "link") continue;
      const cs = window.getComputedStyle ? window.getComputedStyle(btn) : null;
      if (cs && (cs.display === "none" || cs.visibility === "hidden")) continue;
      if (btn.offsetParent === null && (!cs || cs.position !== "fixed")) continue;
      return btn;
    }
    return null;
  }

  function sendEnterTo(el, blurAfter) {
    if (!el) return;
    try { el.focus(); } catch (e) {}
    const startHref = String(location.href || "");

    const finishBlur = () => {
      if (!blurAfter) return;
      setTimeout(() => {
        try {
          if (el && el.isConnected && typeof el.blur === "function") el.blur();
        } catch (e) {}
        lastFocusedEl = null;
        lastStateKey = "0||0";
      }, 260);
    };

    const opts = { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true, cancelable: true, composed: true };
    const kdOk = el.dispatchEvent(new KeyboardEvent("keydown", opts));
    el.dispatchEvent(new KeyboardEvent("keypress", opts));
    el.dispatchEvent(new KeyboardEvent("keyup", opts));

    // Multiline prose textareas (e.g. forum replies) should insert a newline unless they are search boxes
    if (el.tagName === "TEXTAREA" && !isSearchLikeTextarea(el)) {
      if (kdOk) insertTextInto(el, "\n");
      finishBlur();
      return;
    }

    const form = el.form
      || (el.closest ? el.closest("form") : null)
      || (isSearchLikeTextarea(el) ? document.querySelector("form#tsf, form[role='search'], form[action='/search']") : null);

    if (form) {
      let submitSawEvent = false;
      let submitPrevented = false;
      let navigating = false;
      const trackSubmit = (ev) => {
        if (ev.target === form) {
          submitSawEvent = true;
          if (ev.defaultPrevented) submitPrevented = true;
        }
      };
      const markNav = () => { navigating = true; };
      form.addEventListener("submit", trackSubmit, false);
      window.addEventListener("submit", trackSubmit, false);
      window.addEventListener("beforeunload", markNav, { once: true });
      window.addEventListener("pagehide", markNav, { once: true });
      try {
        if (typeof form.requestSubmit === "function") {
          form.requestSubmit();
        } else {
          const ev = new Event("submit", { bubbles: true, cancelable: true });
          form.dispatchEvent(ev);
          if (!ev.defaultPrevented) {
            HTMLFormElement.prototype.submit.call(form);
          }
        }
      } catch (e) {
        submitPrevented = true;
      } finally {
        form.removeEventListener("submit", trackSubmit, false);
        window.removeEventListener("submit", trackSubmit, false);
      }

      // Google mobile (<form id="tsf" action="/search" data-submitfalse="q"> with <textarea name="q">)
      // intercepts requestSubmit() with preventDefault() / stopPropagation() without throwing.
      // Fall back to native form.submit() if the page did not navigate and the field has non-empty text.
      const hasAction = !!(form.getAttribute("action") || "").trim();
      const hasVal = typeof el.value === "string" ? el.value.trim().length > 0 : true;
      if ((submitPrevented || !submitSawEvent) && hasAction && hasVal) {
        setTimeout(() => {
          window.removeEventListener("beforeunload", markNav);
          window.removeEventListener("pagehide", markNav);
          if (!navigating && String(location.href || "") === startHref && form.isConnected) {
            try {
              HTMLFormElement.prototype.submit.call(form);
            } catch (e) {}
          }
        }, 120);
      } else {
        setTimeout(() => {
          window.removeEventListener("beforeunload", markNav);
          window.removeEventListener("pagehide", markNav);
        }, 250);
      }
      finishBlur();
      return;
    }

    // Support Google Sign-In and SPA forms without native <form> submit
    const nextBtn = findSubmitButton(document);
    if (nextBtn && typeof nextBtn.click === "function") {
      try { nextBtn.click(); } catch (e) {}
    }
    finishBlur();
  }

  function sendBackspaceTo(el) {
    if (!el) return;
    try { el.focus(); } catch (e) {}
    const isInput = el.tagName === "INPUT" || el.tagName === "TEXTAREA";
    const before = isInput ? el.value : null;
    let ok = false;
    try {
      ok = document.execCommand("delete", false, null);
    } catch (e) {
      ok = false;
    }
    if (isInput && (!ok || el.value === before)) {
      const start = typeof el.selectionStart === "number" ? el.selectionStart : el.value.length;
      const end = typeof el.selectionEnd === "number" ? el.selectionEnd : el.value.length;
      let next = el.value;
      let pos = start;
      if (end > start) {
        next = el.value.slice(0, start) + el.value.slice(end);
      } else if (start > 0) {
        next = el.value.slice(0, start - 1) + el.value.slice(start);
        pos = start - 1;
      }
      setNativeValue(el, next);
      try { el.setSelectionRange(pos, pos); } catch (e) {}
      try {
        el.dispatchEvent(new InputEvent("input", {
          bubbles: true,
          composed: true,
          inputType: "deleteContentBackward"
        }));
      } catch (e) {
        el.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
      }
      el.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
    }
  }

  function focusNextField(el) {
    const all = Array.prototype.slice.call(document.querySelectorAll("input, textarea, [contenteditable='true']"))
      .filter((x) => isEditable(x) && x.offsetParent !== null);
    if (!all.length) return;
    const idx = all.indexOf(el);
    const next = all[(idx + 1) % all.length];
    if (next) {
      next.focus();
      setTimeout(reportFocus, 20);
    }
  }

  function findOtpInput(preferred) {
    if (preferred && isEditable(preferred) && preferred.offsetParent !== null) {
      return preferred;
    }
    const selectors = [
      "input[autocomplete='one-time-code']",
      "input[name='totpPin']",
      "input[id='idvPin']",
      "input[id='totpPin']",
      "input[inputmode='numeric']",
      "input[type='tel']",
      "input[name*='otp' i]",
      "input[name*='code' i]",
      "input[name*='pin' i]",
      "input[id*='otp' i]",
      "input[id*='code' i]",
      "input[id*='pin' i]"
    ];
    for (let i = 0; i < selectors.length; i++) {
      const cand = document.querySelector(selectors[i]);
      if (cand && isEditable(cand) && cand.offsetParent !== null) {
        return cand;
      }
    }
    return preferred || null;
  }

  function fillOtpCode(code, preferred) {
    // 3rd defense-in-depth layer: strictly 4-8 ASCII digits only
    if (typeof code !== "string" || !/^[0-9]{4,8}$/.test(code)) return;
    const target = findOtpInput(preferred);
    if (!target) return;

    // Support split single-digit OTP boxes (e.g. 6 inputs with maxLength === 1)
    if (target.tagName === "INPUT" && target.maxLength === 1) {
      const boxes = Array.prototype.slice.call(document.querySelectorAll("input"))
        .filter((x) => isEditable(x) && x.offsetParent !== null && x.maxLength === 1);
      const startIdx = Math.max(0, boxes.indexOf(target));
      if (boxes.length - startIdx >= code.length) {
        for (let i = 0; i < code.length; i++) {
          const box = boxes[startIdx + i];
          box.focus();
          setNativeValue(box, code[i]);
          box.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
          box.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
        }
        return;
      }
    }

    // Standard single OTP input field (e.g. Google G-123456, banks, GitHub 2FA)
    target.focus();
    if (target.tagName === "INPUT" || target.tagName === "TEXTAREA") {
      setNativeValue(target, code);
      try { target.setSelectionRange(code.length, code.length); } catch (e) {}
      try {
        target.dispatchEvent(new InputEvent("input", {
          bubbles: true,
          composed: true,
          data: code,
          inputType: "insertFromPaste"
        }));
      } catch (e) {
        target.dispatchEvent(new Event("input", { bubbles: true, composed: true }));
      }
      target.dispatchEvent(new Event("change", { bubbles: true, composed: true }));
    } else {
      insertTextInto(target, code);
    }
  }

  // === Background Command Message Listener ===
  // Handles calendar page capture, OTP autofill, text/key/blur actions forwarded from the service worker.
  chrome.runtime.onMessage.addListener((cmd, _sender, sendResponse) => {
    if (!cmd || !cmd.action) return;
    if (cmd.action === "capture_calendar") {
      if (window !== window.top) return;
      let sel = "";
      try { sel = String(window.getSelection ? window.getSelection().toString() : "").trim().slice(0, 1500); } catch (e) {}
      const detected = (typeof window.__twDetectCalendarEvent === "function") ? window.__twDetectCalendarEvent() : null;
      sendResponse({
        ok: true,
        title: String(document.title || "").slice(0, 200),
        url: String(location.href || ""),
        host: String(location.hostname || "").replace(/^www\./, ""),
        selection: sel,
        detectedEvent: detected
      });
      return true;
    }
    const active = deepActiveElement();
    const el = isEditable(active) ? active : (lastFocusedEl && lastFocusedEl.isConnected && isEditable(lastFocusedEl) ? lastFocusedEl : null);
    if (cmd.action === "otp") {
      fillOtpCode(String(cmd.code || ""), el);
      return;
    }
    if (!el) return;
    if (cmd.action === "text") {
      const bs = Math.min(128, Math.max(0, Number(cmd.backspaces || 0) | 0));
      for (let i = 0; i < bs; i++) sendBackspaceTo(el);
      if (cmd.text) insertTextInto(el, cmd.text);
      if (cmd.enter) sendEnterTo(el, !!cmd.blurAfter);
    } else if (cmd.action === "key") {
      if (cmd.key === "Backspace") sendBackspaceTo(el);
      else if (cmd.key === "Enter") sendEnterTo(el, !!cmd.blurAfter);
      else if (cmd.key === "Tab") focusNextField(el);
    } else if (cmd.action === "blur") {
      if (typeof el.blur === "function") el.blur();
      lastFocusedEl = null;
      lastStateKey = "0||0";
    }
  });

  // === Two-Finger Navigation Gestures & Reddit Modal Unblocker ===
  // Recognizes parallel two-finger horizontal swipes for back/forward and dismisses Reddit app-install overlays.
  // Passive two-finger parallel horizontal swipe anywhere on page -> Back / Forward
  // Distinguishes parallel swipe from pinch-to-zoom and never interferes with 1-finger scrolling.
  if (window === window.top) {
    let g2 = null;
    let hudEl = null;

    function showSwipeHud(dir) {
      if (!hudEl) {
        hudEl = document.createElement("div");
        hudEl.style.cssText = [
          "position:fixed",
          "top:44%",
          "left:50%",
          "transform:translate(-50%,-50%)",
          "z-index:2147483647",
          "padding:10px 20px",
          "border-radius:999px",
          "background:rgba(14,28,51,0.92)",
          "border:1.5px solid #00e5ff",
          "color:#e8f6ff",
          "font:600 15px/1.2 -apple-system,BlinkMacSystemFont,sans-serif",
          "pointer-events:none",
          "box-shadow:0 6px 24px rgba(0,0,0,0.45)"
        ].join(";");
        (document.documentElement || document.body).appendChild(hudEl);
      }
      hudEl.textContent = dir === "back" ? "‹  Wstecz" : "Dalej  ›";
      hudEl.style.display = "block";
    }

    function hideSwipeHud() {
      if (hudEl) {
        hudEl.style.display = "none";
      }
    }

    window.addEventListener("touchstart", (e) => {
      if (e.touches && e.touches.length === 2) {
        const t0 = e.touches[0], t1 = e.touches[1];
        g2 = {
          x0: t0.clientX, y0: t0.clientY,
          x1: t1.clientX, y1: t1.clientY,
          d0: Math.hypot(t1.clientX - t0.clientX, t1.clientY - t0.clientY),
          dir: ""
        };
      } else {
        g2 = null;
        hideSwipeHud();
      }
    }, { capture: true, passive: true });

    window.addEventListener("touchmove", (e) => {
      if (!g2 || !e.touches || e.touches.length !== 2) return;
      const t0 = e.touches[0], t1 = e.touches[1];
      const dx0 = t0.clientX - g2.x0;
      const dy0 = t0.clientY - g2.y0;
      const dx1 = t1.clientX - g2.x1;
      const dy1 = t1.clientY - g2.y1;
      const avgDx = (dx0 + dx1) * 0.5;
      const avgDy = (dy0 + dy1) * 0.5;
      const d1 = Math.hypot(t1.clientX - t0.clientX, t1.clientY - t0.clientY);
      const distDelta = Math.abs(d1 - g2.d0);

      // Parallel check: both fingers move same horizontal direction, not pinching, horizontal dominates
      const sameDir = (dx0 > 18 && dx1 > 18) || (dx0 < -18 && dx1 < -18);
      const notPinch = distDelta < Math.max(42, Math.abs(avgDx) * 0.55);
      const horizontal = Math.abs(avgDx) > Math.abs(avgDy) * 1.45;

      if (sameDir && notPinch && horizontal && Math.abs(avgDx) >= 52) {
        g2.dir = avgDx > 0 ? "back" : "forward";
        showSwipeHud(g2.dir);
      } else {
        g2.dir = "";
        hideSwipeHud();
      }
    }, { capture: true, passive: true });

    const finishTwoFinger = () => {
      if (g2 && g2.dir) {
        const dir = g2.dir;
        g2 = null;
        hideSwipeHud();
        try {
          chrome.runtime.sendMessage({ type: "nav", dir });
        } catch (e) {
          if (dir === "back") history.back();
          else history.forward();
        }
      } else {
        g2 = null;
        hideSwipeHud();
      }
    };

    window.addEventListener("touchend", finishTwoFinger, { capture: true, passive: true });
    window.addEventListener("touchcancel", () => {
      g2 = null;
      hideSwipeHud();
    }, { capture: true, passive: true });

    // Unblock aggressive Reddit "Get the Reddit app to keep exploring" modal overlays
    // using targeted selectors, Top-Layer <dialog> closing, Shadow DOM text checks,
    // debounced observation, and instant tap-on-backdrop dismissal (zero full-DOM walks).
    if (location.hostname === "reddit.com" || location.hostname.endsWith(".reddit.com")) {
      const REDDIT_XPROMO_SELECTOR = [
        "xpromo-app-selector",
        "xpromo-new-app-selector",
        "xpromo-bottom-sheet",
        "#xpromo-bottom-sheet",
        "xpromo-blocking-modal",
        "xpromo-nsfw-blocking-modal-desktop",
        "xpromo-nsfw-blocking-container",
        "shreddit-upsell-dialog",
        "[id^='app-upsell-blocking-bottom-sheet']",
        ".configured-xpromo-bottom-sheet",
        ".configured-xpromo",
        ".XPromoPopup",
        ".XPromoPopupRpl",
        ".XPromoBlockingModal",
        "shreddit-async-loader[bundlename*='xpromo']",
        "shreddit-async-loader[bundlename*='app_selector']",
        "shreddit-async-loader[bundlename*='blocking_modal']",
        "shreddit-async-loader[bundlename*='upsell']",
        "shreddit-async-loader[bundlename*='bottom_sheet']",
        "rpl-bottom-sheet",
        ".rpl-bottom-sheet",
        "faceplate-bottom-sheet",
        "rpl-modal-card",
        "rpl-dialog",
        "dialog[open]",
        "[role='dialog']",
        "[aria-modal='true']"
      ].join(",");
      const XPROMO_TEXT_RE = /(get the reddit app|get the app|reddit app|open in app|use the app|better in the app|continue in browser|otw[oó]rz w? ?aplikacj[eęi]|pobierz aplikacj[eę]|keep exploring|see this post in|see reddit in)/i;
      const XPROMO_EXPLICIT_RE = /(xpromo|app[-_]?upsell|upsell[-_]?dialog|app[-_]?selector)/i;
      const SCROLL_LOCK_CLASSES = ["scroll-disabled", "overflow-hidden", "scroll-is-blocked", "rpl-scroll-lock"];
      let redditObserver = null;
      let redditTimer = null;
      let redditRunning = false;
      let lastRedditRunAt = 0;

      const collectShallowText = (el, depth) => {
        if (!el || depth > 2) return "";
        let out = "";
        try {
          if (el.textContent) out += " " + el.textContent.slice(0, 600);
          if (el.shadowRoot) {
            if (el.shadowRoot.textContent) out += " " + el.shadowRoot.textContent.slice(0, 600);
            const nested = el.shadowRoot.querySelectorAll("rpl-modal-card, rpl-bottom-sheet, faceplate-bottom-sheet, dialog, [role='dialog'], a[href]");
            for (let i = 0; i < nested.length && i < 8; i++) {
              const n = nested[i];
              if (n.tagName === "A" && /play\.google\.com\/store\/apps\/details\?.*com\.reddit|reddit\.app\.link/i.test(String(n.href || ""))) {
                return out + " get the reddit app";
              }
              if (n.shadowRoot) out += collectShallowText(n, depth + 1);
            }
          }
          if (el.querySelector && el.querySelector("a[href*='play.google.com/store/apps/details?id=com.reddit'], a[href*='reddit.app.link']")) {
            out += " get the reddit app";
          }
        } catch (e) {}
        return out.slice(0, 1200);
      };

      const isExplicitXpromoEl = (el) => {
        if (!el || el.nodeType !== 1) return false;
        const tag = (el.tagName || "").toLowerCase();
        const id = String(el.id || "");
        const cls = typeof el.className === "string" ? el.className : (el.getAttribute("class") || "");
        const bundle = String(el.getAttribute("bundlename") || "");
        return XPROMO_EXPLICIT_RE.test(tag + " " + id + " " + cls + " " + bundle);
      };

      const isRedditAppNagEl = (el) => {
        if (!el || el.nodeType !== 1) return false;
        if (isExplicitXpromoEl(el)) return true;
        return XPROMO_TEXT_RE.test(collectShallowText(el, 0));
      };

      const unlockScrollIfLocked = (el) => {
        if (!el || !el.style) return;
        const cs = window.getComputedStyle ? window.getComputedStyle(el) : null;
        if (el.style.overflow === "hidden" || el.style.overflowY === "hidden" || (cs && cs.overflowY === "hidden")) {
          el.style.setProperty("overflow-y", "auto", "important");
        }
        if (el.style.position === "fixed" || (cs && cs.position === "fixed")) {
          el.style.setProperty("position", "static", "important");
        }
        if (el.style.pointerEvents === "none" || (cs && cs.pointerEvents === "none")) {
          el.style.setProperty("pointer-events", "auto", "important");
        }
        if (el.hasAttribute && el.hasAttribute("inert")) {
          el.removeAttribute("inert");
        }
      };

      const unlockRedditPage = () => {
        const targets = [document.documentElement, document.body, document.querySelector("shreddit-app"), document.querySelector("main")];
        for (let i = 0; i < targets.length; i++) {
          const t = targets[i];
          if (!t) continue;
          if (t.classList) {
            for (let k = 0; k < SCROLL_LOCK_CLASSES.length; k++) {
              t.classList.remove(SCROLL_LOCK_CLASSES[k]);
            }
          }
          unlockScrollIfLocked(t);
        }
      };

      const closeTopLayerDialogsIn = (root, depth) => {
        if (!root || depth > 2) return;
        try {
          if (root.tagName === "DIALOG" && typeof root.close === "function") {
            try { root.close(); } catch (e) {}
            if (root.hasAttribute("open")) root.removeAttribute("open");
          }
          const scope = root.shadowRoot || root;
          if (scope && scope.querySelectorAll) {
            const dlgs = scope.querySelectorAll("dialog[open], faceplate-bottom-sheet[open], rpl-bottom-sheet[open], rpl-dialog[open]");
            for (let i = 0; i < dlgs.length && i < 8; i++) {
              const d = dlgs[i];
              if (typeof d.close === "function") {
                try { d.close(); } catch (e) {}
              }
              if (d.hasAttribute && d.hasAttribute("open")) d.removeAttribute("open");
              if (d.style) {
                d.style.setProperty("display", "none", "important");
                d.style.setProperty("pointer-events", "none", "important");
              }
              if (d.shadowRoot) closeTopLayerDialogsIn(d, depth + 1);
            }
          }
        } catch (e) {}
      };

      const dismissOverlayEl = (el) => {
        if (!el || el.nodeType !== 1) return false;
        const explicit = isExplicitXpromoEl(el);
        try {
          const scopes = el.shadowRoot ? [el.shadowRoot, el] : [el];
          for (let s = 0; s < scopes.length; s++) {
            const btns = scopes[s].querySelectorAll("button, a");
            for (let j = 0; j < btns.length && j < 14; j++) {
              const bt = (btns[j].textContent || "").trim().toLowerCase();
              const aria = String(btns[j].getAttribute("aria-label") || "").trim().toLowerCase();
              if (
                bt.includes("continue") || bt.includes("kontynuuj") ||
                bt === "not now" || bt === "close" || bt === "zamknij" ||
                aria === "close" || aria === "zamknij"
              ) {
                try { btns[j].click(); } catch (e) {}
                break;
              }
            }
          }
        } catch (e) {}
        closeTopLayerDialogsIn(el, 0);
        if (typeof el.close === "function") {
          try { el.close(); } catch (e) {}
        }
        if (el.hasAttribute && el.hasAttribute("open")) el.removeAttribute("open");
        if (el.dataset) el.dataset.twXpromoDismissed = "1";
        if (el.style) {
          el.style.setProperty("display", "none", "important");
          el.style.setProperty("visibility", "hidden", "important");
          el.style.setProperty("pointer-events", "none", "important");
        }
        if (explicit && el.parentNode) {
          try { el.remove(); } catch (e) {}
        }
        return true;
      };

      const dismissXpromoInRoot = (root, depth) => {
        if (!root || !root.querySelectorAll || depth > 2) return false;
        let hidAny = false;
        const nodes = root.querySelectorAll(REDDIT_XPROMO_SELECTOR);
        for (let i = 0; i < nodes.length; i++) {
          const el = nodes[i];
          if (!el) continue;
          const alreadyDone = el.dataset && el.dataset.twXpromoDismissed === "1" && !el.hasAttribute("open") && el.style && el.style.display === "none";
          if (alreadyDone) continue;
          if (!isRedditAppNagEl(el)) {
            if (el.shadowRoot && dismissXpromoInRoot(el.shadowRoot, depth + 1)) {
              hidAny = true;
            }
            continue;
          }
          dismissOverlayEl(el);
          hidAny = true;
        }
        return hidAny;
      };

      const hasRedditScrollLock = () => {
        const roots = [document.documentElement, document.body];
        for (let i = 0; i < roots.length; i++) {
          const r = roots[i];
          if (!r) continue;
          if (r.classList) {
            for (let k = 0; k < SCROLL_LOCK_CLASSES.length; k++) {
              if (r.classList.contains(SCROLL_LOCK_CLASSES[k])) return true;
            }
          }
          if (r.style && (r.style.overflow === "hidden" || r.style.pointerEvents === "none")) return true;
        }
        return false;
      };

      const dismissAllRedditXpromo = () => {
        let hidAny = dismissXpromoInRoot(document, 0);
        const hosts = document.querySelectorAll("shreddit-app, shreddit-experience-tree");
        for (let i = 0; i < hosts.length && i < 4; i++) {
          if (hosts[i] && hosts[i].shadowRoot && dismissXpromoInRoot(hosts[i].shadowRoot, 1)) {
            hidAny = true;
          }
        }
        return hidAny;
      };

      const unblockReddit = () => {
        if (redditRunning || document.hidden) return;
        redditRunning = true;
        lastRedditRunAt = Date.now();
        try {
          const hidAny = dismissAllRedditXpromo();
          if (hidAny || hasRedditScrollLock()) {
            unlockRedditPage();
          }
          if (redditObserver) redditObserver.takeRecords();
        } catch (e) {
        } finally {
          redditRunning = false;
        }
      };

      // Direct tap-to-dismiss on the empty backdrop above a Reddit app-nag sheet/modal:
      // uses composedPath() to pierce Shadow DOM natively with zero full-DOM walks.
      const handleRedditBackdropTap = (ev) => {
        try {
          const path = typeof ev.composedPath === "function" ? ev.composedPath() : [];
          if (!path.length) return;
          const topEl = path[0];
          const topTag = topEl && topEl.tagName ? topEl.tagName.toUpperCase() : "";
          const topCls = (topEl && typeof topEl.className === "string") ? topEl.className : (topEl && topEl.getAttribute ? (topEl.getAttribute("class") || "") : "");
          const topPart = (topEl && topEl.getAttribute) ? (topEl.getAttribute("part") || "") : "";
          const tappedBackdropLike =
            topTag === "DIALOG" ||
            /(backdrop|scrim|overlay|inset-0|modal[-_]?bg|sheet[-_]?bg|dimmer)/i.test(topCls + " " + topPart);

          for (let i = 0; i < path.length; i++) {
            const node = path[i];
            if (!node || node.nodeType !== 1) continue;
            const tag = (node.tagName || "").toLowerCase();
            const isModalHost =
              isExplicitXpromoEl(node) ||
              tag === "dialog" ||
              tag === "rpl-bottom-sheet" ||
              tag === "faceplate-bottom-sheet" ||
              tag === "rpl-modal-card" ||
              tag === "rpl-dialog" ||
              (node.getAttribute && (node.getAttribute("role") === "dialog" || node.getAttribute("aria-modal") === "true"));

            if (isModalHost && isRedditAppNagEl(node)) {
              // If user tapped backdrop or non-interactive empty space on an app-nag overlay, close it immediately
              const interactive = topEl && topEl.closest ? topEl.closest("a, button, input, textarea, select") : null;
              if (tappedBackdropLike || !interactive) {
                ev.preventDefault();
                ev.stopPropagation();
                dismissOverlayEl(node);
                unlockRedditPage();
                return;
              }
            }
          }

          // Fallback: if user tapped a dark full-screen scrim/backdrop above an app-nag sheet
          // rendered as a sibling node, dismiss both the open app-nag sheet and the backdrop.
          const isInteractiveLeaf = topTag === "A" || topTag === "BUTTON" || topTag === "INPUT" || topTag === "TEXTAREA";
          if (!isInteractiveLeaf && (tappedBackdropLike || (topEl && topEl.nodeType === 1 && topEl !== document.body && topEl !== document.documentElement))) {
            const cs = (topEl && topEl.nodeType === 1 && window.getComputedStyle) ? window.getComputedStyle(topEl) : null;
            const isFixedOverlay = !!(cs && (cs.position === "fixed" || (cs.position === "absolute" && parseInt(cs.zIndex || "0", 10) >= 10)));
            if (tappedBackdropLike || isFixedOverlay) {
              if (dismissAllRedditXpromo()) {
                if (tappedBackdropLike && topEl && topEl.style) {
                  topEl.style.setProperty("display", "none", "important");
                  topEl.style.setProperty("pointer-events", "none", "important");
                }
                unlockRedditPage();
                ev.preventDefault();
                ev.stopPropagation();
              }
            }
          }
        } catch (e) {}
      };
      window.addEventListener("click", handleRedditBackdropTap, true);

      const scheduleRedditUnblock = (delayMs) => {
        if (redditTimer !== null || document.hidden) return;
        const sinceLast = Date.now() - lastRedditRunAt;
        const wait = Math.max(delayMs, Math.max(0, 500 - sinceLast));
        redditTimer = setTimeout(() => {
          redditTimer = null;
          unblockReddit();
        }, wait);
      };

      const startRedditGuard = () => {
        unblockReddit();
        setTimeout(unblockReddit, 600);
        setTimeout(unblockReddit, 1600);
        setTimeout(unblockReddit, 3200);
        if (document.body && !redditObserver) {
          redditObserver = new MutationObserver((records) => {
            if (redditRunning || redditTimer !== null || document.hidden) return;
            for (let i = 0; i < records.length && i < 16; i++) {
              const added = records[i].addedNodes;
              if (added && added.length > 0) {
                for (let j = 0; j < added.length && j < 8; j++) {
                  if (added[j] && added[j].nodeType === 1) {
                    scheduleRedditUnblock(350);
                    return;
                  }
                }
              }
            }
          });
          redditObserver.observe(document.body, { childList: true, subtree: true });
          window.addEventListener("pagehide", () => {
            if (redditTimer !== null) {
              clearTimeout(redditTimer);
              redditTimer = null;
            }
            if (redditObserver) {
              redditObserver.disconnect();
              redditObserver = null;
            }
            window.removeEventListener("click", handleRedditBackdropTap, true);
          }, { once: true });
        }
      };
      if (document.readyState === "loading") {
        window.addEventListener("DOMContentLoaded", startRedditGuard, { once: true });
      } else {
        startRedditGuard();
      }
    }
  }

  // === Ad Close Button Reliability Handler ===
  // Intercepts close taps on ad containers and cross-origin ad iframes so they collapse cleanly without redirect hijacks.
  // Reliable Ad Close ("✕" / "Zamknij") handler across both top-level DOM and cross-origin ad iframes.
  // Ensures tapping an ad's close button genuinely closes the ad container instead of failing or
  // hijacking the tap into an advertiser redirect, without affecting regular site dialogs.
  (() => {
    const CLOSE_TEXT_RE = /^(x|×|✕|✖|╳|✕\s*zamknij|zamknij(\s+reklam[eę])?|close(\s+ad)?|skip(\s+ad)?|pomi[nń](\s+reklam[eę])?|ukryj)$/i;
    const CLOSE_ATTR_RE = /(close|dismiss|zamknij|pomin|skip|hide[-_]?ad|ad[-_]?close|btn[-_]?close|ic[-_]?close)/i;
    const AD_BOX_RE = /(^|[-_\s])(ad|ads|adv|advert|advertising|reklam[a-z]*|banner|billboard|interstitial|vignette|sticky[-_]?ad|outstream|adslot|adbox|adwrap|adcontainer|adunit|adsbygoogle|dfp|gpt[-_]?ad|onet[-_]?ad|inpl[-_]?ad|int[-_]?ad|wp[-_]?ad|promo[-_]?box|autopromocja|sponsored|taboola|outbrain|criteo|mgid|teads|optad)([-_\s]|$)/i;
    const AD_LABEL_RE = /\b(reklama|autopromocja|materiał promocyjny|material promocyjny|sponsored|advertisement)\b/i;

    function getElMeta(el) {
      if (!el || el.nodeType !== 1) return "";
      const cls = typeof el.className === "string" ? el.className : (el.getAttribute("class") || "");
      return [
        el.id || "",
        cls,
        el.getAttribute("aria-label") || "",
        el.getAttribute("title") || "",
        el.getAttribute("data-testid") || "",
        el.getAttribute("data-ad") || "",
        el.getAttribute("data-slot") || "",
        el.getAttribute("name") || ""
      ].join(" ");
    }

    function findCloseTrigger(startEl) {
      let el = startEl;
      for (let i = 0; i < 4 && el && el.nodeType === 1; i++) {
        const tag = (el.tagName || "").toUpperCase();
        if (tag === "HTML" || tag === "BODY") break;
        const meta = getElMeta(el);
        let candidate = CLOSE_ATTR_RE.test(meta);
        if (!candidate && el.childElementCount <= 3) {
          const txt = (el.textContent || "").trim();
          if (txt.length > 0 && txt.length <= 22 && CLOSE_TEXT_RE.test(txt)) {
            candidate = true;
          }
        }
        if (candidate) {
          const rect = el.getBoundingClientRect ? el.getBoundingClientRect() : null;
          if (!rect || (rect.width <= 160 && rect.height <= 90)) {
            return el;
          }
        }
        el = el.parentElement;
      }
      return null;
    }

    function isLikelyAdBox(el) {
      if (!el || el.nodeType !== 1) return false;
      const tag = (el.tagName || "").toUpperCase();
      if (tag === "HTML" || tag === "BODY" || tag === "MAIN" || tag === "ARTICLE" || tag === "HEADER" || tag === "NAV") {
        return false;
      }
      const meta = getElMeta(el);
      if (AD_BOX_RE.test(meta)) return true;
      if (tag === "INS" && /adsbygoogle/i.test(meta)) return true;
      try {
        const cs = window.getComputedStyle(el);
        const isFloating = cs.position === "fixed" || cs.position === "sticky" || (cs.position === "absolute" && parseInt(cs.zIndex || "0", 10) >= 50);
        if (isFloating) {
          const rect = el.getBoundingClientRect();
          if (rect.width >= 180 && rect.height >= 40) {
            const snippet = (el.innerText || "").slice(0, 400);
            if (AD_LABEL_RE.test(snippet)) return true;
            if (el.querySelector && el.querySelector("iframe, ins.adsbygoogle")) {
              // Avoid false positives on main app wrappers
              if (rect.height <= window.innerHeight * 0.96) return true;
            }
          }
        }
      } catch (e) {}
      return false;
    }

    function findEnclosingAdBox(triggerEl) {
      let cur = triggerEl ? triggerEl.parentElement : null;
      let best = null;
      for (let depth = 0; depth < 9 && cur && cur.nodeType === 1; depth++) {
        const tag = (cur.tagName || "").toUpperCase();
        if (tag === "HTML" || tag === "BODY") break;
        if (isLikelyAdBox(cur)) {
          best = cur;
        }
        cur = cur.parentElement;
      }
      return best;
    }

    function collapseAdElement(box) {
      if (!box || !box.style) return;
      box.style.setProperty("display", "none", "important");
      box.style.setProperty("visibility", "hidden", "important");
      box.style.setProperty("height", "0px", "important");
      box.style.setProperty("min-height", "0px", "important");
      box.style.setProperty("max-height", "0px", "important");
      box.style.setProperty("pointer-events", "none", "important");
      try {
        const unlock = (node) => {
          if (!node || !node.style) return;
          const cs = window.getComputedStyle ? window.getComputedStyle(node) : null;
          if (node.style.overflow === "hidden" || (cs && cs.overflowY === "hidden")) {
            node.style.overflow = "auto";
          }
          if (node.style.position === "fixed" || (cs && cs.position === "fixed")) {
            node.style.position = "static";
          }
        };
        unlock(document.documentElement);
        unlock(document.body);
      } catch (e) {}
    }

    // Top-level listener: collapse any ad iframe whose internal "✕" button was tapped
    if (window === window.top) {
      window.addEventListener("message", (ev) => {
        if (!ev || !ev.data || ev.data.__techwebCloseAdFrame !== true) return;
        const frames = document.querySelectorAll("iframe");
        for (let i = 0; i < frames.length; i++) {
          if (frames[i].contentWindow === ev.source) {
            const box = findEnclosingAdBox(frames[i]) || frames[i];
            collapseAdElement(box);
            break;
          }
        }
      });
    }

    function handleAdCloseEvent(e) {
      const target = e.target;
      const trigger = findCloseTrigger(target);
      if (!trigger) return;

      if (window !== window.top) {
        // Inside an iframe: if it looks like an ad frame, collapse locally AND ask top window to collapse the iframe
        const locMeta = (location.hostname + " " + location.pathname + " " + (document.title || "")).toLowerCase();
        const inAdFrame = AD_BOX_RE.test(locMeta) || AD_LABEL_RE.test((document.body && document.body.innerText || "").slice(0, 300)) || (window.innerHeight < 750 && !!findEnclosingAdBox(trigger));
        if (inAdFrame) {
          e.preventDefault();
          e.stopImmediatePropagation();
          try { window.top.postMessage({ __techwebCloseAdFrame: true }, "*"); } catch (err) {}
          const localBox = findEnclosingAdBox(trigger);
          if (localBox) collapseAdElement(localBox);
        }
        return;
      }

      const adBox = findEnclosingAdBox(trigger);
      if (!adBox) return;

      // Prevent fake "✕" links from redirecting into advertiser pages
      const wrappingLink = trigger.closest ? trigger.closest("a[href]") : null;
      if (wrappingLink) {
        e.preventDefault();
        e.stopImmediatePropagation();
      }
      collapseAdElement(adBox);
    }

    // Capture click only (avoid non-passive touchend on document so compositor-thread scrolling stays 60fps).
    document.addEventListener("click", handleAdCloseEvent, true);
  })();

  // === Sailfish OS Sensor PostMessage Relay ===
  // Relays location/motion requests from MAIN-world page-sensors.js after verifying secure context and permissions.
  // Isolated-world relay for Sailfish OS Geolocation & Motion/Orientation sensors
  // (Uses window.postMessage for cross-world structured clone and independently verifies Permissions API)
  (function initSailfishSensorRelay() {
    function reply(id, payload) {
      window.postMessage({ __twSensorRes: true, id: id, payload: payload || { ok: false } }, "*");
    }

    window.addEventListener("message", async (ev) => {
      if (ev.source !== window) return;
      const d = ev.data;
      if (!d || d.__twSensorReq !== true || typeof d.id !== "number" || !d.kind) return;

      if (d.kind === "location") {
        if (!window.isSecureContext) {
          reply(d.id, { ok: false, code: 1, message: "Only secure origins are allowed" });
          return;
        }
        try {
          if (navigator.permissions && navigator.permissions.query) {
            const st = await navigator.permissions.query({ name: "geolocation" });
            if (!st || st.state !== "granted") {
              reply(d.id, { ok: false, code: 1, message: "User denied Geolocation" });
              return;
            }
          } else {
            reply(d.id, { ok: false, code: 1, message: "Permissions API unavailable" });
            return;
          }
        } catch (e) {
          reply(d.id, { ok: false, code: 1, message: "Permission check failed" });
          return;
        }
      }

      try {
        chrome.runtime.sendMessage(
          { type: "sensor", kind: String(d.kind), params: d.params || {} },
          (resp) => {
            if (chrome.runtime.lastError) {
              reply(d.id, { ok: false, code: 2, message: "Bridge unavailable" });
            } else {
              reply(d.id, resp || { ok: false });
            }
          }
        );
      } catch (e) {
        reply(d.id, { ok: false, code: 2, message: "Extension context error" });
      }
    });
  })();

  // === Tech-Calendar Event Detection ===
  // Scans top-level pages for schema.org JSON-LD events, Google Calendar links, and .ics links for 1-tap handoff.
  // Tech-Calendar Event Detector (top-level page only):
  // Scans schema.org JSON-LD Events & Google Calendar / .ics links for 1-tap handoff to Tech-Calendar.
  if (window === window.top) {
    (function initTechCalendarDetector() {
      const EVENT_TYPES = new Set([
        "Event", "MusicEvent", "SportsEvent", "TheaterEvent", "BusinessEvent",
        "EducationEvent", "SocialEvent", "Festival", "ScreeningEvent",
        "ExhibitionEvent", "CourseInstance", "SaleEvent", "FoodEvent",
        "FlightReservation", "LodgingReservation", "MedicalAppointment"
      ]);

      function hasEventType(obj) {
        if (!obj || typeof obj !== "object") return false;
        const t = obj["@type"];
        if (typeof t === "string") return EVENT_TYPES.has(t);
        if (Array.isArray(t)) return t.some((x) => typeof x === "string" && EVENT_TYPES.has(x));
        return false;
      }

      function flattenJsonLd(node, out) {
        if (!node || out.length >= 4) return;
        if (Array.isArray(node)) {
          for (let i = 0; i < node.length; i++) flattenJsonLd(node[i], out);
          return;
        }
        if (typeof node !== "object") return;
        if (hasEventType(node)) {
          out.push(node);
          return;
        }
        if (Array.isArray(node["@graph"])) {
          flattenJsonLd(node["@graph"], out);
        }
      }

      function extractLocation(loc) {
        if (!loc) return "";
        if (typeof loc === "string") return loc.trim();
        if (Array.isArray(loc)) return extractLocation(loc[0]);
        if (typeof loc === "object") {
          const parts = [];
          if (typeof loc.name === "string" && loc.name.trim()) parts.push(loc.name.trim());
          const addr = loc.address;
          if (typeof addr === "string" && addr.trim()) {
            parts.push(addr.trim());
          } else if (addr && typeof addr === "object") {
            const aParts = [addr.streetAddress, addr.addressLocality].filter((x) => typeof x === "string" && x.trim());
            if (aParts.length) parts.push(aParts.join(", "));
          }
          if (!parts.length && typeof loc.url === "string") parts.push(loc.url.trim());
          return parts.join(" — ").slice(0, 240);
        }
        return "";
      }

      function detectCalendarEvent() {
        const host = String(location.hostname || "").replace(/^www\./, "");
        // 1. JSON-LD schema.org Event
        try {
          const scripts = document.querySelectorAll("script[type='application/ld+json']");
          const found = [];
          for (let i = 0; i < scripts.length && found.length < 2; i++) {
            const raw = (scripts[i].textContent || "").trim();
            if (!raw || raw.length > 120000) continue;
            try {
              flattenJsonLd(JSON.parse(raw), found);
            } catch (e) {}
          }
          function stripCalText(v, maxLen) {
            const raw = String(v || "").replace(/[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+/g, " ");
            // Decode entities safely in detached textarea/text-only pass without executing scripts
            const decoded = raw.replace(/&lt;/gi, "<").replace(/&gt;/gi, ">").replace(/&amp;/gi, "&").replace(/&quot;/gi, '"').replace(/&#x3c;/gi, "<").replace(/&#x3e;/gi, ">").replace(/&#60;/g, "<").replace(/&#62;/g, ">");
            return decoded.replace(/<[^>]*>/g, " ").replace(/\s+/g, " ").trim().slice(0, maxLen);
          }
          for (let i = 0; i < found.length; i++) {
            const ev = found[i];
            const name = stripCalText(ev.name || (ev.reservationFor && ev.reservationFor.name) || "", 180);
            const start = stripCalText(ev.startDate || ev.checkinTime || (ev.reservationFor && ev.reservationFor.departureTime) || "", 40);
            const end = stripCalText(ev.endDate || ev.checkoutTime || (ev.reservationFor && ev.reservationFor.arrivalTime) || "", 40);
            if (name && start) {
              const rawEvUrl = String(ev.url || "").trim();
              const safeEvUrl = /^https?:\/\//i.test(rawEvUrl) ? rawEvUrl : String(location.href || "");
              return {
                kind: "jsonld",
                title: name,
                startIso: start,
                endIso: end,
                location: stripCalText(extractLocation(ev.location || (ev.reservationFor && ev.reservationFor.location)), 240),
                description: stripCalText(ev.description || "", 1200),
                url: safeEvUrl.slice(0, 800),
                sourceLabel: host
              };
            }
          }
        } catch (e) {}

        // 2. Explicit "Add to Calendar" links (Google Calendar template or .ics/webcal)
        try {
          const links = document.querySelectorAll("a[href]");
          for (let i = 0; i < links.length && i < 300; i++) {
            const href = String(links[i].href || "");
            if (!href) continue;
            if (/^https:\/\/calendar\.google\.com\/calendar\/render\?/i.test(href) && /[?&]text=/i.test(href)) {
              const u = new URL(href);
              const title = (u.searchParams.get("text") || document.title || "").trim();
              if (title) {
                return {
                  kind: "gcal",
                  gcalUrl: href.slice(0, 2000),
                  title: title.slice(0, 180),
                  url: String(location.href || "").slice(0, 800),
                  sourceLabel: host
                };
              }
            }
            if (/^(?:https?|webcal):\/\/[^\s]+\.ics(?:$|\?)/i.test(href)) {
              const linkText = String(links[i].textContent || "").trim();
              const title = (linkText && linkText.length >= 3 && linkText.length <= 120) ? linkText : String(document.title || "iCalendar").slice(0, 120);
              return {
                kind: "ics_url",
                icsUrl: href.replace(/^webcal:/i, "https:").slice(0, 1000),
                title: title,
                url: String(location.href || "").slice(0, 800),
                sourceLabel: host
              };
            }
          }
        } catch (e) {}

        return null;
      }

      window.__twDetectCalendarEvent = detectCalendarEvent;

      let lastSig = "";
      let scanTimer = null;

      function reportCalendarDetection() {
        const ev = detectCalendarEvent();
        const sig = ev ? JSON.stringify([ev.kind, ev.title, ev.startIso || ev.gcalUrl || ev.icsUrl || ""]) : "";
        if (sig === lastSig) return;
        lastSig = sig;
        try {
          chrome.runtime.sendMessage({
            type: "calendar_detect",
            url: String(location.href || ""),
            event: ev
          });
        } catch (e) {}
      }

      function scheduleScan(delayMs) {
        if (scanTimer) clearTimeout(scanTimer);
        scanTimer = setTimeout(() => {
          scanTimer = null;
          if (document.hidden) return;
          if (typeof window.requestIdleCallback === "function") {
            window.requestIdleCallback(() => {
              if (!document.hidden) reportCalendarDetection();
            }, { timeout: 2500 });
          } else {
            reportCalendarDetection();
          }
        }, delayMs);
      }

      if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", () => scheduleScan(450), { once: true });
      } else {
        scheduleScan(450);
      }
      window.addEventListener("load", () => scheduleScan(700), { once: true });
      window.addEventListener("popstate", () => scheduleScan(600));
    })();
  }

  // === Long-Press Page/Link Actions & TikTok Web Guard ===
  // Triggers native page-action sheets on 520ms touch holds and intercepts TikTok mobile app-store link traps.
  // Long-press on webpage or link -> trigger native Tech-Web Page Actions (Copy / Add to Bookmarks)
  try {
    if (window === window.top) {
      let lpTimer = null;
      let lpStartX = 0;
      let lpStartY = 0;
      let lpFiredAt = 0;

      function cancelLongPress() {
        if (lpTimer) {
          clearTimeout(lpTimer);
          lpTimer = null;
        }
      }

      function findTargetLink(node) {
        let cur = node;
        for (let depth = 0; cur && depth < 8; depth++) {
          if (cur.tagName && cur.tagName.toUpperCase() === "A" && cur.href) {
            const href = String(cur.href || "").trim();
            if (/^https?:\/\//i.test(href)) return cur;
          }
          cur = cur.parentElement;
        }
        return null;
      }

      window.addEventListener("touchstart", (ev) => {
        cancelLongPress();
        if (!ev.touches || ev.touches.length !== 1) return;
        const target = ev.target;
        if (isEditable(target)) return;
        const t = ev.touches[0];
        lpStartX = t.clientX;
        lpStartY = t.clientY;
        lpTimer = setTimeout(() => {
          lpTimer = null;
          const selText = (window.getSelection ? String(window.getSelection() || "").trim() : "");
          if (selText.length > 0) return;
          const linkEl = findTargetLink(target);
          const url = linkEl ? String(linkEl.href || "").trim() : String(location.href || "").trim();
          if (!/^https?:\/\//i.test(url)) return;
          let title = "";
          if (linkEl) {
            title = String(linkEl.innerText || linkEl.getAttribute("aria-label") || linkEl.title || "").replace(/\s+/g, " ").trim();
          }
          if (!title) {
            title = String(document.title || "").replace(/\s+/g, " ").trim();
          }
          lpFiredAt = Date.now();
          try {
            chrome.runtime.sendMessage({
              type: "longpress_action",
              url: url.slice(0, 1000),
              title: title.slice(0, 120),
              isLink: !!linkEl
            }).catch(() => {});
          } catch (e) {}
        }, 520);
      }, { capture: true, passive: true });

      window.addEventListener("touchmove", (ev) => {
        if (!lpTimer || !ev.touches || !ev.touches.length) return;
        const t = ev.touches[0];
        if (Math.abs(t.clientX - lpStartX) > 14 || Math.abs(t.clientY - lpStartY) > 14) {
          cancelLongPress();
        }
      }, { capture: true, passive: true });

      window.addEventListener("touchend", cancelLongPress, { capture: true, passive: true });
      window.addEventListener("touchcancel", cancelLongPress, { capture: true, passive: true });
      window.addEventListener("scroll", cancelLongPress, { capture: true, passive: true });

      window.addEventListener("contextmenu", (ev) => {
        if (Date.now() - lpFiredAt < 700) {
          ev.preventDefault();
          ev.stopPropagation();
        }
      }, true);

      window.addEventListener("click", (ev) => {
        if (Date.now() - lpFiredAt < 450) {
          ev.preventDefault();
          ev.stopPropagation();
        }
      }, true);
    }
  } catch (e) {}

  // TikTok in-browser search & login helper: block onelink.me / app-store / intent hijacks & keep UI inside viewport
  try {
    if (window === window.top && /(?:^|\.)tiktok\.com$/i.test(String(location.hostname || ""))) {
      function isTrapHref(href) {
        const s = String(href || "");
        if (/^(?:intent|snssdk\d*|tiktok|musically|market):\/\//i.test(s)) return true;
        try {
          const parsed = new URL(s);
          const h = parsed.hostname.toLowerCase();
          const p = parsed.pathname.toLowerCase();
          if (h === "onelink.me" || h.endsWith(".onelink.me")) return true;
          if (h === "play.google.com" && p.startsWith("/store/apps/details") && (parsed.searchParams.get("id") || "").toLowerCase().indexOf("com.zhiliaoapp") === 0) return true;
          if ((h === "tiktok.com" || h === "www.tiktok.com" || h === "m.tiktok.com") && /^\/download(?:-link)?/i.test(p)) return true;
        } catch (e) {}
        return false;
      }

      function resolveTrapDest(href, txt) {
        try {
          const parsed = new URL(String(href || ""));
          const h = parsed.hostname.toLowerCase();
          if (h === "onelink.me" || h.endsWith(".onelink.me")) {
            const afDp = parsed.searchParams.get("af_dp") || "";
            let kw = parsed.searchParams.get("keyword") || parsed.searchParams.get("search_keyword") || "";
            if (afDp && afDp.indexOf("?") >= 0) {
              const dp = new URLSearchParams(afDp.slice(afDp.indexOf("?") + 1));
              if (!kw) kw = dp.get("keyword") || dp.get("search_keyword") || "";
            }
            if (kw) return "https://www.tiktok.com/search?q=" + encodeURIComponent(kw);
            if (/search/i.test(afDp)) return "https://www.tiktok.com/search";
          }
        } catch (e) {}
        if (/log\s*in|sign\s*in|zaloguj|konto|account|profile/i.test(txt) || /login|auth/i.test(href)) {
          return "https://www.tiktok.com/login/phone-or-email/email";
        }
        return "";
      }

      function ensureMobileViewportMeta() {
        try {
          let meta = document.querySelector('meta[name="viewport"]');
          const desired = "width=device-width, initial-scale=1.0, maximum-scale=5.0, viewport-fit=cover";
          if (!meta && document.head) {
            meta = document.createElement("meta");
            meta.name = "viewport";
            meta.content = desired;
            document.head.appendChild(meta);
          } else if (meta && !/width=device-width/i.test(meta.content || "")) {
            meta.content = desired;
          }
        } catch (e) {}
      }

      document.addEventListener("DOMContentLoaded", ensureMobileViewportMeta, { once: true });
      ensureMobileViewportMeta();

      window.addEventListener("click", (ev) => {
        const el = ev.target && ev.target.closest ? ev.target.closest("a, button") : null;
        if (!el) return;
        const href = String(el.getAttribute("href") || el.href || "");
        const txt = String(el.innerText || el.getAttribute("aria-label") || "").trim().toLowerCase();
        if (href && isTrapHref(href)) {
          ev.preventDefault();
          ev.stopPropagation();
          const dest = resolveTrapDest(href, txt);
          if (dest) location.href = dest;
          return;
        }
        // On TikTok mobile, tapping "Open TikTok" / "Get app" tries to open external xdg-open handler
        if (/^(?:open\s+tiktok|otwórz\s+w\s+aplikacji|pobierz\s+aplikację|get\s+app)$/i.test(txt)) {
          ev.preventDefault();
          ev.stopPropagation();
        }
      }, true);
    }
  } catch (e) {}
})();
