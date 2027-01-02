/* SPDX-License-Identifier: GPL-3.0-or-later */
// Manifest V3 service worker for Tech-Web's built-in control extension.
// Bridges tab navigation, mobile/desktop viewport headers, TikTok app-trap redirects,
// Child profile guards, sensor queries, and Maliit text commands with techweb-control-bridge.py.
// === Bridge Configuration, Viewport Constants & DNR Header Sync ===
// Loads per-session ephemeral bridge URL and scoped token dynamically from config.json
// (bypassing MV3 Service Worker ScriptCache so every launch picks up fresh credentials).
let BRIDGE = "";
let BRIDGE_TOKEN = "";
let IS_CHILD = false;
let BLOCK_INTERNAL = true;
let HOME_URL = "https://www.google.com";
let currentViewportMode = "mobile";
let _configLoadedPromise = null;

function ensureConfigLoaded() {
  if (_configLoadedPromise) return _configLoadedPromise;
  _configLoadedPromise = (async () => {
    try {
      const resp = await fetch(chrome.runtime.getURL("config.json"), { cache: "no-store" });
      if (resp && resp.ok) {
        const cfg = await resp.json();
        if (cfg && typeof cfg === "object") {
          const bUrl = cfg.TECHWEB_BRIDGE_URL || cfg.bridgeUrl;
          const bTok = cfg.TECHWEB_BRIDGE_TOKEN || cfg.bridgeToken;
          const isCh = (typeof cfg.TECHWEB_IS_CHILD === "boolean") ? cfg.TECHWEB_IS_CHILD : cfg.isChild;
          const blkInt = (typeof cfg.TECHWEB_BLOCK_INTERNAL === "boolean") ? cfg.TECHWEB_BLOCK_INTERNAL : cfg.blockInternal;
          const hUrl = cfg.TECHWEB_HOME_URL || cfg.homeUrl;
          const vpMode = cfg.TECHWEB_VIEWPORT_MODE || cfg.viewportMode;
          if (typeof bUrl === "string" && bUrl) BRIDGE = bUrl;
          if (typeof bTok === "string") BRIDGE_TOKEN = bTok;
          if (typeof isCh === "boolean") IS_CHILD = isCh;
          if (typeof blkInt === "boolean") BLOCK_INTERNAL = blkInt;
          if (typeof hUrl === "string" && hUrl) HOME_URL = hUrl;
          if (vpMode === "desktop" || vpMode === "mobile") {
            currentViewportMode = vpMode;
          }
        }
      }
    } catch (e) {}
  })();
  return _configLoadedPromise;
}

function bridgeHeaders(extra) {
  const h = Object.assign({}, extra || {});
  if (BRIDGE_TOKEN) {
    h["X-TechWeb-Token"] = BRIDGE_TOKEN;
  }
  return h;
}

const MOBILE_UA = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";
const DESKTOP_UA = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
const MOBILE_ZOOM = 1.30; // 500 DIP kiosk floor / 1.30 ~= 385 CSS px (standard smartphone viewport!)
const DESKTOP_ZOOM = 1.0;
const DNR_UA_RULE_ID = 9001;
const DNR_TIKTOK_RULE_ID = 9002;

function isTikTokHostUrl(u) {
  try {
    return /(?:^|\.)tiktok\.com$/i.test(new URL(String(u || "")).hostname || "");
  } catch (e) {
    return false;
  }
}

async function syncViewportHeaders(mode) {
  if (!chrome.declarativeNetRequest || !chrome.declarativeNetRequest.updateDynamicRules) return;
  const isMobile = mode !== "desktop";
  const reqHeaders = isMobile
    ? [
        { header: "User-Agent", operation: "set", value: MOBILE_UA },
        { header: "Sec-CH-UA-Mobile", operation: "set", value: "?1" },
        { header: "Sec-CH-UA-Platform", operation: "set", value: '"Android"' },
        { header: "Sec-CH-UA-Platform-Version", operation: "set", value: '"14.0.0"' },
        { header: "Sec-CH-UA-Model", operation: "set", value: '"Pixel 8"' },
        { header: "Viewport-Width", operation: "set", value: "385" }
      ]
    : [
        { header: "User-Agent", operation: "set", value: DESKTOP_UA },
        { header: "Sec-CH-UA-Mobile", operation: "set", value: "?0" },
        { header: "Sec-CH-UA-Platform", operation: "set", value: '"Linux"' },
        { header: "Sec-CH-UA-Model", operation: "remove" },
        { header: "Viewport-Width", operation: "remove" }
      ];
  // TikTok deliberately blocks search results & browser login on Mobile UA (forcing app/onelink traps);
  // override tiktok.com with clean Desktop Chrome UA + Client Hints so full search & login work natively in-browser!
  const tiktokHeaders = [
    { header: "User-Agent", operation: "set", value: DESKTOP_UA },
    { header: "Sec-CH-UA-Mobile", operation: "set", value: "?0" },
    { header: "Sec-CH-UA-Platform", operation: "set", value: '"Linux"' },
    { header: "Sec-CH-UA-Model", operation: "remove" },
    { header: "Viewport-Width", operation: "remove" }
  ];
  const allTypes = [
    "main_frame", "sub_frame", "xmlhttprequest", "script",
    "stylesheet", "image", "font", "media", "other"
  ];
  try {
    await chrome.declarativeNetRequest.updateDynamicRules({
      removeRuleIds: [DNR_UA_RULE_ID, DNR_TIKTOK_RULE_ID],
      addRules: [
        {
          id: DNR_UA_RULE_ID,
          priority: 2,
          action: {
            type: "modifyHeaders",
            requestHeaders: reqHeaders
          },
          condition: {
            urlFilter: "|http",
            resourceTypes: allTypes
          }
        },
        {
          id: DNR_TIKTOK_RULE_ID,
          priority: 5,
          action: {
            type: "modifyHeaders",
            requestHeaders: tiktokHeaders
          },
          condition: {
            requestDomains: ["tiktok.com"],
            resourceTypes: allTypes
          }
        }
      ]
    });
  } catch (e) {}
}

const lastZoomKeyByTab = new Map();

async function applyTabZoom(tabId, knownUrl, force) {
  if (!chrome.tabs || typeof chrome.tabs.setZoom !== "function") return;
  let tabUrl = String(knownUrl || "");
  if (!tabUrl) {
    try {
      const t = await chrome.tabs.get(tabId);
      tabUrl = String((t && t.url) || "");
    } catch (e) {}
  }
  const isTikTok = isTikTokHostUrl(tabUrl);
  const zoomKey = `${currentViewportMode}|${isTikTok ? 1 : 0}`;
  if (!force && lastZoomKeyByTab.get(tabId) === zoomKey) {
    return;
  }
  // Keep tiktok.com at 1.0x (500 CSS px) so TikTok's full web search & 483px login modal fit 100% on screen
  const targetZoom = (currentViewportMode === "desktop" || isTikTok) ? DESKTOP_ZOOM : MOBILE_ZOOM;
  try {
    await chrome.tabs.setZoomSettings(tabId, { mode: "automatic", scope: "per-tab" }).catch(() => {});
    const cur = await chrome.tabs.getZoom(tabId).catch(() => 0);
    if (Math.abs(Number(cur || 0) - targetZoom) > 0.02) {
      await chrome.tabs.setZoom(tabId, targetZoom).catch(() => {});
    }
    lastZoomKeyByTab.set(tabId, zoomKey);
  } catch (e) {}
}

async function setViewportMode(mode, reloadActive) {
  currentViewportMode = (mode === "desktop") ? "desktop" : "mobile";
  lastZoomKeyByTab.clear();
  await syncViewportHeaders(currentViewportMode);
  try {
    const allTabs = await chrome.tabs.query({ currentWindow: true });
    for (const t of allTabs) {
      await applyTabZoom(t.id, t.url, true);
    }
    if (reloadActive) {
      const active = await getActiveTab();
      if (active) {
        await chrome.tabs.reload(active.id, { bypassCache: true }).catch(() => {});
      }
    }
  } catch (e) {}
}

// === TikTok App-Trap Unwrapping & Child Profile Guards ===
// Rewrites TikTok onelink/download redirects back to web URLs and blocks internal chrome:// pages in Child mode.
function sanitizeTikTokHttpsUrl(candidate) {
  try {
    const parsed = new URL(String(candidate || "").trim());
    const h = parsed.hostname.toLowerCase();
    if (parsed.protocol === "https:" && !parsed.username && !parsed.password &&
        (h === "tiktok.com" || h === "www.tiktok.com" || h === "m.tiktok.com")) {
      return parsed.href;
    }
  } catch (e) {}
  return "";
}

function resolveTikTokAppTrapUrl(u) {
  const s = String(u || "");
  if (!s) return "";
  let parsed;
  try {
    parsed = new URL(s);
  } catch (e) {
    return "";
  }
  const proto = parsed.protocol.toLowerCase();
  if (proto !== "http:" && proto !== "https:") return "";
  const host = parsed.hostname.toLowerCase();
  const path = parsed.pathname.toLowerCase();
  const isOneLinkHost = host === "onelink.me" || host.endsWith(".onelink.me");
  const isKnownTikTokOneLink = /^(?:snssdk\d*|tiktok|m|www)\.onelink\.me$/i.test(host);
  const isOneLink = isKnownTikTokOneLink || (isOneLinkHost && /tiktok|snssdk/i.test(parsed.href));
  const isTikTokHost = host === "tiktok.com" || host === "www.tiktok.com" || host === "m.tiktok.com";
  const isPlayTikTok = host === "play.google.com" && path.startsWith("/store/apps/details") && (parsed.searchParams.get("id") || "").toLowerCase() === "com.zhiliaoapp.musically";
  const isTrap = isOneLink
    || (isTikTokHost && /^\/(?:download(?:-link)?|activity\/download)/i.test(path))
    || isPlayTikTok
    || (isTikTokHost && (parsed.searchParams.get("open_app") === "1" || parsed.searchParams.get("launch_app") === "1"));
  if (!isTrap) return "";

  try {
    const afDp = parsed.searchParams.get("af_dp") || "";
    const canonical = parsed.searchParams.get("canonical") || "";
    let keyword = parsed.searchParams.get("keyword") || parsed.searchParams.get("search_keyword") || "";
    let paramsUrl = "";
    if (afDp) {
      const qIdx = afDp.indexOf("?");
      if (qIdx >= 0) {
        const dpParams = new URLSearchParams(afDp.slice(qIdx + 1));
        if (!keyword) keyword = dpParams.get("keyword") || dpParams.get("search_keyword") || "";
        paramsUrl = dpParams.get("params_url") || "";
      }
      if (/^snssdk\d*:\/\/search/i.test(afDp) || keyword) {
        return keyword
          ? ("https://www.tiktok.com/search?q=" + encodeURIComponent(keyword))
          : "https://www.tiktok.com/search";
      }
      if (/login|signin|auth/i.test(afDp)) {
        return "https://www.tiktok.com/login/phone-or-email/email";
      }
      const vidMatch = afDp.match(/\/(?:aweme\/)?detail\/(\d+)/i);
      if (vidMatch && vidMatch[1]) {
        return "https://www.tiktok.com/video/" + vidMatch[1];
      }
    }
    if (keyword) {
      return "https://www.tiktok.com/search?q=" + encodeURIComponent(keyword);
    }
    if (/login|signin|auth/i.test(s)) {
      return "https://www.tiktok.com/login/phone-or-email/email";
    }
    const safeCanon = sanitizeTikTokHttpsUrl(canonical);
    if (safeCanon) return safeCanon;
    const safeParams = sanitizeTikTokHttpsUrl(paramsUrl);
    if (safeParams) return safeParams;
  } catch (e) {}
  return "https://www.tiktok.com/foryou";
}

function canonicalizeUrlForPolicy(u) {
  let s = String(u || "").replace(/[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]+/g, "").trim();
  if (!s) return "";
  try { s = s.normalize("NFKC"); } catch (e) {}
  for (let i = 0; i < 3; i++) {
    try {
      const dec = decodeURIComponent(s);
      if (dec === s) break;
      s = dec;
    } catch (e) {
      break;
    }
  }
  s = s.replace(/[\x00-\x1f\x7f]+/g, "").trim();
  const qIdx = s.search(/[?#]/);
  if (qIdx >= 0) {
    return s.slice(0, qIdx).replace(/\\/g, "/") + s.slice(qIdx);
  }
  return s.replace(/\\/g, "/");
}

let polling = false;
const lastLoggedUrlByTab = new Map();

function isBlockedInternalUrl(u) {
  if (!u) return false;
  const raw = String(u);
  // Fast path for normal ASCII http(s):// tabs (avoids NFKC/decodeURIComponent GC churn on every tab update)
  if (/^https?:\/\/[^\\\s]/i.test(raw) && !/[\x00-\x1f\x7f\u200e\u200f\u202a-\u202e\u2066-\u2069]/.test(raw)) {
    return false;
  }
  const low = canonicalizeUrlForPolicy(raw).toLowerCase();
  if (!low || low === "about:blank") return false;
  if (/^(?:file|javascript|vbscript|data|blob|filesystem|chrome-extension):/.test(low)) {
    return true;
  }
  if (!IS_CHILD || !BLOCK_INTERNAL) return false;
  // In Child mode allow strictly http://, https://, and exact about:blank (CWE-180/CWE-184)
  if (/^https?:\/\//.test(low)) return false;
  return true;
}

// === Bridge State Sync, Command Execution & Long-Poll Loop ===
// Pushes tab lists to the QML compositor and executes queued navigation, tab, IM, and calendar commands.
async function postJson(path, body) {
  try {
    await ensureConfigLoaded();
    if (!BRIDGE) return;
    await fetch(BRIDGE + path, {
      method: "POST",
      headers: bridgeHeaders({ "Content-Type": "application/json" }),
      body: JSON.stringify(body || {})
    });
  } catch (e) {
    // Bridge may be restarting
  }
}

let pushTabsTimer = null;
function schedulePushTabsState(delayMs = 80) {
  if (pushTabsTimer !== null) return;
  pushTabsTimer = setTimeout(() => {
    pushTabsTimer = null;
    pushTabsState();
  }, delayMs);
}

async function pushTabsState() {
  try {
    const allTabs = await chrome.tabs.query({ currentWindow: true });
    const active = allTabs.find((t) => t.active) || allTabs[0] || null;
    const tabs = allTabs.map((t) => ({
      id: String(t.id),
      title: String(t.title || t.url || "Tab").slice(0, 60),
      url: String(t.url || ""),
      active: !!(active && t.id === active.id)
    }));
    await postJson("/ext/state", {
      url: active ? String(active.url || "") : "",
      title: active ? String(active.title || "Tech-Web") : "Tech-Web",
      canGoBack: true,
      canGoForward: true,
      tabs
    });
  } catch (e) {
    // Ignore transient query errors
  }
}

async function getActiveTab() {
  const tabs = await chrome.tabs.query({ active: true, currentWindow: true });
  return tabs && tabs.length ? tabs[0] : null;
}

async function executeCommand(cmd) {
  if (!cmd || !cmd.action) return;
  const tab = await getActiveTab();
  try {
    switch (cmd.action) {
      case "navigate":
        if (tab) {
          await chrome.tabs.update(tab.id, { url: cmd.url });
        } else {
          await chrome.tabs.create({ url: cmd.url });
        }
        break;
      case "back":
        if (tab) await chrome.tabs.goBack(tab.id).catch(() => {});
        break;
      case "forward":
        if (tab) await chrome.tabs.goForward(tab.id).catch(() => {});
        break;
      case "reload":
        if (tab) await chrome.tabs.reload(tab.id);
        break;
      case "newtab": {
        const opts = { url: cmd.url || HOME_URL, active: true };
        if (tab && typeof tab.windowId === "number") {
          opts.windowId = tab.windowId;
        }
        await chrome.tabs.create(opts);
        break;
      }
      case "openapp": {
        const targetUrl = String(cmd.url || HOME_URL);
        let targetHost = "";
        try {
          targetHost = new URL(targetUrl).hostname.replace(/^www\./, "").toLowerCase();
        } catch (e) {}
        const all = await chrome.tabs.query({ currentWindow: true });
        let match = null;
        if (targetHost) {
          match = all.find((t) => {
            try {
              return new URL(String(t.url || "")).hostname.replace(/^www\./, "").toLowerCase() === targetHost;
            } catch (e) {
              return false;
            }
          }) || null;
        }
        if (match) {
          await chrome.tabs.update(match.id, { active: true });
        } else if (tab) {
          await chrome.tabs.update(tab.id, { url: targetUrl });
        } else {
          await chrome.tabs.create({ url: targetUrl, active: true });
        }
        break;
      }
      case "switchtab":
        if (cmd.id) await chrome.tabs.update(Number(cmd.id), { active: true });
        break;
      case "closetab":
        if (cmd.id) await chrome.tabs.remove(Number(cmd.id));
        break;
      case "text":
      case "key":
      case "blur":
      case "otp":
        if (tab) {
          await chrome.tabs.sendMessage(tab.id, cmd).catch(() => {});
        }
        return;
      case "viewport_mode":
        await setViewportMode(String(cmd.mode || "mobile"), cmd.reload !== false);
        break;
      case "capture_calendar": {
        let captured = null;
        if (tab) {
          captured = await new Promise((resolve) => {
            try {
              chrome.tabs.sendMessage(tab.id, { action: "capture_calendar" }, (resp) => {
                if (chrome.runtime.lastError) resolve(null);
                else resolve(resp || null);
              });
            } catch (e) {
              resolve(null);
            }
          });
        }
        await postJson("/calendar/draft", captured || {
          title: tab ? String(tab.title || "Tech-Web") : "Tech-Web",
          url: tab ? String(tab.url || "") : "",
          selection: ""
        });
        return;
      }
    }
  } catch (e) {
    // Ignore command failures on restricted chrome:// tabs
  }
  await pushTabsState();
}

async function pollLoop() {
  if (polling) return;
  polling = true;
  try {
    await ensureConfigLoaded();
    while (polling) {
      if (!BRIDGE) {
        await new Promise((r) => setTimeout(r, 300));
        continue;
      }
      const ctrl = typeof AbortController === "function" ? new AbortController() : null;
      const timer = ctrl ? setTimeout(() => ctrl.abort(), 22000) : null;
      try {
        const resp = await fetch(BRIDGE + "/ext/poll", {
          cache: "no-store",
          headers: bridgeHeaders(),
          signal: ctrl ? ctrl.signal : undefined
        });
        if (timer !== null) clearTimeout(timer);
        if (resp.ok) {
          const data = await resp.json();
          if (data && Array.isArray(data.commands)) {
            for (const cmd of data.commands) {
              await executeCommand(cmd);
            }
          }
        } else {
          await new Promise((r) => setTimeout(r, 400));
        }
      } catch (e) {
        if (timer !== null) clearTimeout(timer);
        await new Promise((r) => setTimeout(r, 500));
      }
    }
  } finally {
    polling = false;
  }
}

// === Tab, Message, Keepalive & Sensor Script Registration ===
// Reacts to tab updates, relays focus/calendar/longpress/sensor messages, and registers MAIN-world sensors.
chrome.tabs.onUpdated.addListener(async (tabId, info, tab) => {
  await ensureConfigLoaded();
  const curUrl = String(info.url || (tab && tab.url) || "");
  const tiktokWebDest = curUrl ? resolveTikTokAppTrapUrl(curUrl) : "";
  if (tiktokWebDest) {
    chrome.tabs.update(tabId, { url: tiktokWebDest }).catch(() => {});
    return;
  }
  if ((info.status === "loading" || info.status === "complete") && /^https?:\/\//i.test(curUrl)) {
    applyTabZoom(tabId, curUrl);
  }
  if (curUrl && isBlockedInternalUrl(curUrl)) {
    if (IS_CHILD) {
      postJson("/ext/bypass", { context: "internal_page", details: curUrl });
      postJson("/ext/visit", {
        url: curUrl,
        title: "Blocked internal page",
        status: "blocked",
        reason: "internal_url_blocked"
      });
    }
    chrome.tabs.update(tabId, { url: HOME_URL }).catch(() => {});
    return;
  }
  if (IS_CHILD && curUrl) {
    if ((info.status === "complete" || info.url) && /^https?:\/\//i.test(curUrl)) {
      const prev = lastLoggedUrlByTab.get(tabId) || "";
      if (info.status === "complete" || curUrl !== prev) {
        lastLoggedUrlByTab.set(tabId, curUrl);
        postJson("/ext/visit", {
          url: curUrl,
          title: String((tab && tab.title) || ""),
          status: "allowed",
          reason: ""
        });
      }
    }
  }
  if (info.url) postJson("/ext/calendar", { hasEvent: false });
  if (info.status || info.title || info.url) schedulePushTabsState();
});
chrome.tabs.onActivated.addListener(() => {
  postJson("/ext/calendar", { hasEvent: false });
  schedulePushTabsState(20);
});
chrome.tabs.onCreated.addListener(async (tab) => {
  await ensureConfigLoaded();
  if (tab && typeof tab.id === "number") {
    const pending = String(tab.pendingUrl || tab.url || "");
    if (pending && isBlockedInternalUrl(pending)) {
      if (IS_CHILD) {
        postJson("/ext/bypass", { context: "internal_page", details: pending });
        postJson("/ext/visit", {
          url: pending,
          title: "Blocked internal page",
          status: "blocked",
          reason: "internal_url_blocked"
        });
      }
      chrome.tabs.update(tab.id, { url: HOME_URL }).catch(() => {});
      return;
    }
    const tiktokWebDest = pending ? resolveTikTokAppTrapUrl(pending) : "";
    if (tiktokWebDest) {
      chrome.tabs.update(tab.id, { url: tiktokWebDest }).catch(() => {});
    }
    applyTabZoom(tab.id, pending, true);
  }
  schedulePushTabsState(40);
});
chrome.tabs.onRemoved.addListener((tabId) => {
  lastLoggedUrlByTab.delete(tabId);
  lastZoomKeyByTab.delete(tabId);
  schedulePushTabsState(40);
});

chrome.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg) return;
  if (msg.type === "focus") {
    postJson("/ext/focus", {
      focused: !!msg.focused,
      placeholder: String(msg.placeholder || ""),
      isPassword: !!msg.isPassword
    });
  } else if (msg.type === "calendar_detect") {
    if (sender && sender.tab && sender.tab.active === false) return;
    if (msg.event && msg.event.title) {
      postJson("/ext/calendar", {
        hasEvent: true,
        event: msg.event,
        pageUrl: String(msg.url || "")
      });
    } else {
      postJson("/ext/calendar", { hasEvent: false });
    }
  } else if (msg.type === "longpress_action") {
    if (sender && sender.tab && sender.tab.active === false) return;
    if (msg.url) {
      postJson("/ext/longpress", {
        url: String(msg.url || ""),
        title: String(msg.title || ""),
        isLink: !!msg.isLink
      });
    }
  } else if (msg.type === "nav") {
    executeCommand({ action: msg.dir === "forward" ? "forward" : "back" });
  } else if (msg.type === "sensor") {
    const kind = String(msg.kind || "");
    const params = msg.params || {};
    let endpoint = "";
    if (kind === "location") {
      const hi = params.highAccuracy ? "1" : "0";
      const mw = Number(params.maxWait) || 3.0;
      endpoint = `/sensors/location?highAccuracy=${hi}&maxWait=${encodeURIComponent(String(mw))}`;
    } else if (kind === "motion") {
      endpoint = "/sensors/motion";
    }
    if (!endpoint) {
      sendResponse({ ok: false });
      return false;
    }
    ensureConfigLoaded()
      .then(() => fetch(BRIDGE + endpoint, { cache: "no-store", headers: bridgeHeaders() }))
      .then((r) => (r.ok ? r.json() : { ok: false, code: 2 }))
      .then((data) => sendResponse(data || { ok: false }))
      .catch(() => sendResponse({ ok: false, code: 2, message: "Bridge unreachable" }));
    return true;
  }
});

chrome.runtime.onConnect.addListener((port) => {
  if (port && port.name === "techweb-keepalive") {
    pollLoop();
  }
});

if (chrome.alarms) {
  chrome.alarms.create("techweb-keepalive", { periodInMinutes: 0.4 });
  chrome.alarms.onAlarm.addListener(() => {
    pollLoop();
  });
}

// page-sensors.js is statically declared in manifest.json (world: MAIN, all_frames: true).
// Avoid duplicate dynamic registration via chrome.scripting.registerContentScripts.

ensureConfigLoaded().then(() => {
  syncViewportHeaders(currentViewportMode);
  chrome.tabs.query({ currentWindow: true }).then((tabs) => {
    for (const t of tabs) applyTabZoom(t.id, t.url, true);
  }).catch(() => {});
  pushTabsState();
  pollLoop();
});
