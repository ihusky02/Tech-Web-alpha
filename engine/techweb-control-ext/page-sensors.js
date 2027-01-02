/* SPDX-License-Identifier: GPL-3.0-or-later */
// MAIN-world script injected at document_start to expose mobile/TikTok Client Hints and bridge
// standard Web Geolocation and DeviceMotion/DeviceOrientation APIs to Sailfish OS middleware.
(function () {
  if (window.__techWebSensorsHooked) return;
  window.__techWebSensorsHooked = true;

  // === Client Hints Compatibility & App-Scheme Trap Guard ===
  // Aligns navigator.userAgentData with DNR headers and unwraps TikTok onelink/intent popups.
  // 0. True Mobile Client Hints (navigator.userAgentData / maxTouchPoints) + TikTok Full-Web Compatibility
  try {
    const isTikTok = /(?:^|\.)tiktok\.com$/i.test(String(location.hostname || ""));
    const DESKTOP_UA_STR = "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
    const mobileBrands = [
      { brand: "Chromium", version: "131" },
      { brand: "Not_A Brand", version: "24" }
    ];
    const fullBrands = [
      { brand: "Chromium", version: "131.0.0.0" },
      { brand: "Not_A Brand", version: "24.0.0.0" }
    ];
    if (isTikTok) {
      // Match our DNR Desktop Chrome headers on tiktok.com so TikTok renders full search results & in-browser login
      const desktopUaData = {
        brands: mobileBrands,
        mobile: false,
        platform: "Linux",
        getHighEntropyValues: function () {
          return Promise.resolve({
            brands: mobileBrands,
            fullVersionList: fullBrands,
            mobile: false,
            model: "",
            platform: "Linux",
            platformVersion: "6.6.0",
            architecture: "x86",
            bitness: "64",
            uaFullVersion: "131.0.0.0",
            wow64: false
          });
        },
        toJSON: function () {
          return { brands: mobileBrands, mobile: false, platform: "Linux" };
        }
      };
      try {
        Object.defineProperty(Navigator.prototype, "userAgent", {
          configurable: true,
          get: function () { return DESKTOP_UA_STR; }
        });
      } catch (e) {}
      try {
        Object.defineProperty(Navigator.prototype, "platform", {
          configurable: true,
          get: function () { return "Linux x86_64"; }
        });
      } catch (e) {}
      try {
        Object.defineProperty(Navigator.prototype, "userAgentData", {
          configurable: true,
          get: function () { return desktopUaData; }
        });
      } catch (e) {}
    } else if (/Mobile|Android/i.test(String(navigator.userAgent || ""))) {
      const fakeUaData = {
        brands: mobileBrands,
        mobile: true,
        platform: "Android",
        getHighEntropyValues: function () {
          return Promise.resolve({
            brands: mobileBrands,
            fullVersionList: fullBrands,
            mobile: true,
            model: "Pixel 8",
            platform: "Android",
            platformVersion: "14.0.0",
            architecture: "arm",
            bitness: "64",
            uaFullVersion: "131.0.0.0",
            wow64: false
          });
        },
        toJSON: function () {
          return { brands: mobileBrands, mobile: true, platform: "Android" };
        }
      };
      try {
        Object.defineProperty(Navigator.prototype, "userAgentData", {
          configurable: true,
          get: function () { return fakeUaData; }
        });
      } catch (e) {}
      try {
        if (!navigator.maxTouchPoints || navigator.maxTouchPoints < 5) {
          Object.defineProperty(Navigator.prototype, "maxTouchPoints", {
            configurable: true,
            get: function () { return 5; }
          });
        }
      } catch (e) {}
    }

    // Prevent TikTok / social sites from breaking search & login with intent://, snssdk1233://, or onelink.me traps
    const NativeURL = window.URL;
    const NativeURLSearchParams = window.URLSearchParams;
    const APP_SCHEME_RE = /^(?:intent|snssdk\d*|tiktok|musically|market):\/\//i;
    function resolveTikTokTrap(rawUrl) {
      const s = String(rawUrl || "");
      try {
        if (/^https?:\/\//i.test(s)) {
          const parsed = new NativeURL(s);
          const host = parsed.hostname.toLowerCase();
          const isOneLinkHost = host === "onelink.me" || host.endsWith(".onelink.me");
          const isKnownTikTokOneLink = /^(?:snssdk\d*|tiktok|m|www)\.onelink\.me$/i.test(host);
          if (isKnownTikTokOneLink || (isOneLinkHost && /tiktok|snssdk/i.test(parsed.href))) {
            const afDp = parsed.searchParams.get("af_dp") || "";
            let kw = parsed.searchParams.get("keyword") || parsed.searchParams.get("search_keyword") || "";
            if (afDp && afDp.indexOf("?") >= 0) {
              const dp = new NativeURLSearchParams(afDp.slice(afDp.indexOf("?") + 1));
              if (!kw) kw = dp.get("keyword") || dp.get("search_keyword") || "";
            }
            if (kw) return "https://www.tiktok.com/search?q=" + encodeURIComponent(kw);
            if (/search/i.test(afDp)) return "https://www.tiktok.com/search";
            if (/login|signin|auth/i.test(afDp) || /login|signin|auth/i.test(s)) return "https://www.tiktok.com/login/phone-or-email/email";
            const canon = parsed.searchParams.get("canonical") || "";
            if (canon) {
              try {
                const cu = new NativeURL(canon);
                const ch = cu.hostname.toLowerCase();
                if (cu.protocol === "https:" && !cu.username && !cu.password &&
                    (ch === "tiktok.com" || ch === "www.tiktok.com" || ch === "m.tiktok.com")) {
                  return cu.href;
                }
              } catch (e) {}
            }
            return "https://www.tiktok.com/foryou";
          }
        }
        if (APP_SCHEME_RE.test(s)) {
          if (/^snssdk\d*:\/\/search/i.test(s) && s.indexOf("?") >= 0) {
            const dp = new NativeURLSearchParams(s.slice(s.indexOf("?") + 1));
            const kw = dp.get("keyword") || dp.get("search_keyword") || "";
            if (kw) return "https://www.tiktok.com/search?q=" + encodeURIComponent(kw);
            return "https://www.tiktok.com/search";
          }
          if (/login|signin|auth/i.test(s)) return "https://www.tiktok.com/login/phone-or-email/email";
        }
      } catch (e) {}
      return "";
    }
    const origOpen = window.open;
    if (typeof origOpen === "function") {
      window.open = function (url) {
        const s = String(url || "");
        const resolved = resolveTikTokTrap(s);
        if (resolved) {
          location.href = resolved;
          return null;
        }
        if (APP_SCHEME_RE.test(s) || /play\.google\.com\/store\/apps\/details\?.*id=com\.zhiliaoapp/i.test(s)) {
          if (/(?:^|\.)tiktok\.com$/i.test(location.hostname || "")) {
            location.href = "https://www.tiktok.com/login/phone-or-email/email";
          }
          return null;
        }
        return origOpen.apply(this, arguments);
      };
    }
  } catch (e) {}

  // === Cross-World Sensor RPC Transport ===
  // Sends numbered postMessage requests to the isolated content script and formats W3C geo responses.
  let reqSeq = 1;
  const pending = new Map();

  window.addEventListener("message", function (ev) {
    if (ev.source !== window) return;
    const d = ev.data;
    if (!d || d.__twSensorRes !== true || typeof d.id !== "number") return;
    const cb = pending.get(d.id);
    if (cb) {
      pending.delete(d.id);
      cb(d.payload || { ok: false });
    }
  });

  function callHost(kind, params, timeoutMs) {
    return new Promise(function (resolve) {
      const id = reqSeq++;
      const timer = setTimeout(function () {
        if (pending.has(id)) {
          pending.delete(id);
          resolve({ ok: false, code: 3, message: "Timeout expired" });
        }
      }, timeoutMs || 8000);
      pending.set(id, function (payload) {
        clearTimeout(timer);
        resolve(payload);
      });
      window.postMessage({ __twSensorReq: true, id: id, kind: kind, params: params || {} }, "*");
    });
  }

  function makeGeoError(code, message) {
    return {
      code: code,
      message: String(message || "Position unavailable"),
      PERMISSION_DENIED: 1,
      POSITION_UNAVAILABLE: 2,
      TIMEOUT: 3
    };
  }

  function makeGeoPosition(p) {
    const coords = {
      latitude: Number(p.latitude),
      longitude: Number(p.longitude),
      accuracy: Number(p.accuracy || 50),
      altitude: p.altitude === null || p.altitude === undefined ? null : Number(p.altitude),
      altitudeAccuracy: p.altitudeAccuracy === null || p.altitudeAccuracy === undefined ? null : Number(p.altitudeAccuracy),
      heading: p.heading === null || p.heading === undefined ? null : Number(p.heading),
      speed: p.speed === null || p.speed === undefined ? null : Number(p.speed)
    };
    return {
      coords: coords,
      timestamp: Number(p.timestamp || Date.now()),
      toJSON: function () { return { coords: coords, timestamp: this.timestamp }; }
    };
  }

  async function isGeoGranted() {
    try {
      if (navigator.permissions && navigator.permissions.query) {
        const st = await navigator.permissions.query({ name: "geolocation" });
        return st && st.state === "granted";
      }
    } catch (e) {}
    return false;
  }

  // === Sailfish OS GeoClue Geolocation Shim ===
  // Wraps navigator.geolocation to obtain Chromium permission first, then serve hardware fixes from Sailfish GeoClue.
  // 1. Sailfish OS GeoClue Geolocation bridge (only activates AFTER Chromium's real permission prompt grants access)
  if (window.isSecureContext && navigator.geolocation) {
    const geo = navigator.geolocation;
    const geoProto = (typeof Geolocation !== "undefined" && Geolocation.prototype)
      ? Geolocation.prototype
      : Object.getPrototypeOf(geo);
    const origGet = (geoProto && typeof geoProto.getCurrentPosition === "function")
      ? geoProto.getCurrentPosition.bind(geo)
      : geo.getCurrentPosition.bind(geo);
    const origClear = (geoProto && typeof geoProto.clearWatch === "function")
      ? geoProto.clearWatch.bind(geo)
      : geo.clearWatch.bind(geo);
    const activeWatches = new Map();
    let watchSeq = 900000;

    async function fetchSailfishPosition(options) {
      const hi = !!(options && options.enableHighAccuracy);
      const userTimeout = (options && typeof options.timeout === "number" && isFinite(options.timeout))
        ? Math.max(1000, Math.min(12000, options.timeout))
        : (hi ? 6500 : 4500);
      const maxWait = Math.max(1.0, Math.min(5.5, (userTimeout - 800) / 1000.0));
      return await callHost("location", { highAccuracy: hi, maxWait: maxWait }, userTimeout + 1500);
    }

    async function getGeoPermissionStatus() {
      try {
        if (navigator.permissions && navigator.permissions.query) {
          return await navigator.permissions.query({ name: "geolocation" });
        }
      } catch (e) {}
      return null;
    }

    async function gatedGetPosition(successCb, errorCb, options) {
      if (typeof successCb !== "function") return;
      const errOut = typeof errorCb === "function" ? errorCb : function () {};

      const deliverSailfish = async function () {
        const res = await fetchSailfishPosition(options);
        if (res && res.ok && res.position) {
          successCb(makeGeoPosition(res.position));
        } else {
          errOut(makeGeoError((res && res.code) || 2, (res && res.message) || "Position unavailable"));
        }
      };

      const permStatus = await getGeoPermissionStatus();
      if (permStatus && permStatus.state === "denied") {
        errOut(makeGeoError(1, "User denied Geolocation"));
        return;
      }
      if (permStatus && permStatus.state === "granted") {
        await deliverSailfish();
        return;
      }

      // state === "prompt" (or Permissions API unavailable):
      // Trigger Chromium's genuine native Polish permission bubble WITHOUT a short timeout!
      let settled = false;
      const finishSuccess = function (pos) {
        if (settled) return;
        settled = true;
        cleanup();
        successCb(pos);
      };
      const finishError = function (err) {
        if (settled) return;
        settled = true;
        cleanup();
        errOut(err);
      };

      const onPermChange = async function () {
        if (settled || !permStatus) return;
        if (permStatus.state === "granted") {
          settled = true;
          cleanup();
          await deliverSailfish();
        } else if (permStatus.state === "denied") {
          finishError(makeGeoError(1, "User denied Geolocation"));
        }
      };

      const cleanup = function () {
        if (permStatus && permStatus.removeEventListener) {
          try { permStatus.removeEventListener("change", onPermChange); } catch (e) {}
        }
      };

      if (permStatus && permStatus.addEventListener) {
        try { permStatus.addEventListener("change", onPermChange); } catch (e) {}
      }

      origGet(
        function (nativePos) {
          finishSuccess(nativePos);
        },
        async function (nativeErr) {
          if (settled) return;
          if (nativeErr && nativeErr.code === 1) {
            finishError(nativeErr);
            return;
          }
          const granted = await isGeoGranted();
          if (!granted) {
            finishError(nativeErr || makeGeoError(1, "User denied Geolocation"));
            return;
          }
          settled = true;
          cleanup();
          await deliverSailfish();
        },
        {
          enableHighAccuracy: false,
          maximumAge: (options && typeof options.maximumAge === "number") ? options.maximumAge : 0
        }
      );
    }

    const wrappedWatch = function (successCb, errorCb, options) {
      const wid = watchSeq++;
      let stopped = false;
      let timerId = null;
      const entry = {
        stop: function () {
          stopped = true;
          if (timerId !== null) {
            clearTimeout(timerId);
            timerId = null;
          }
        }
      };
      activeWatches.set(wid, entry);

      const poll = async function () {
        if (stopped) return;
        if (document.hidden) {
          timerId = setTimeout(poll, 4000);
          return;
        }
        const granted = await isGeoGranted();
        if (!granted || stopped) {
          if (!stopped && typeof errorCb === "function") {
            errorCb(makeGeoError(1, "User denied Geolocation"));
          }
          activeWatches.delete(wid);
          return;
        }
        const res = await fetchSailfishPosition(options);
        if (stopped) return;
        if (res && res.ok && res.position) {
          try { successCb(makeGeoPosition(res.position)); } catch (e) {}
        } else if (typeof errorCb === "function") {
          try { errorCb(makeGeoError((res && res.code) || 2, (res && res.message) || "Position unavailable")); } catch (e) {}
        }
        if (!stopped) {
          timerId = setTimeout(poll, 3500);
        }
      };

      // First tick runs through Chromium's real permission gate
      gatedGetPosition(
        function (pos) {
          if (stopped) return;
          try { successCb(pos); } catch (e) {}
          if (!stopped) timerId = setTimeout(poll, 3500);
        },
        function (err) {
          if (stopped) return;
          if (typeof errorCb === "function") {
            try { errorCb(err); } catch (e) {}
          }
          if (err && err.code === 1) {
            entry.stop();
            activeWatches.delete(wid);
          } else if (!stopped) {
            timerId = setTimeout(poll, 4500);
          }
        },
        options
      );

      return wid;
    };

    const wrappedClear = function (wid) {
      const entry = activeWatches.get(wid);
      if (entry) {
        entry.stop();
        activeWatches.delete(wid);
        return;
      }
      try { origClear(wid); } catch (e) {}
    };

    const targets = geoProto ? [geoProto, geo] : [geo];
    for (let i = 0; i < targets.length; i++) {
      try {
        Object.defineProperty(targets[i], "getCurrentPosition", {
          configurable: true,
          writable: true,
          value: gatedGetPosition
        });
        Object.defineProperty(targets[i], "watchPosition", {
          configurable: true,
          writable: true,
          value: wrappedWatch
        });
        Object.defineProperty(targets[i], "clearWatch", {
          configurable: true,
          writable: true,
          value: wrappedClear
        });
      } catch (e) {}
    }

    window.addEventListener("pagehide", function () {
      activeWatches.forEach(function (entry) { entry.stop(); });
      activeWatches.clear();
    });
  }

  // === Sailfish OS sensorfwd Motion & Orientation Shim ===
  // Activates on-demand polling only while deviceorientation/devicemotion listeners are attached and permitted.
  // 2. Sailfish OS sensorfwd Motion & Orientation bridge (only active when listeners exist AND allowed in Tech-Web settings)
  if (window.isSecureContext) {
    let oriListeners = 0;
    let motListeners = 0;
    let motionTimer = null;
    let sensorsBlocked = false;
    const SENSOR_EVENTS = {
      deviceorientation: "ori",
      deviceorientationabsolute: "ori",
      devicemotion: "mot"
    };

    function stopMotionLoop() {
      if (motionTimer !== null) {
        clearTimeout(motionTimer);
        motionTimer = null;
      }
    }

    async function motionTick() {
      motionTimer = null;
      if (sensorsBlocked || (oriListeners <= 0 && motListeners <= 0)) return;
      if (document.hidden) {
        motionTimer = setTimeout(motionTick, 1000);
        return;
      }
      const res = await callHost("motion", {}, 2000);
      if (!res || res.allowed === false) {
        sensorsBlocked = true;
        return;
      }
      if (res.ok) {
        if (oriListeners > 0 && res.orientation) {
          try {
            const o = res.orientation;
            const oev = new DeviceOrientationEvent("deviceorientation", {
              alpha: o.alpha,
              beta: o.beta,
              gamma: o.gamma,
              absolute: !!o.absolute
            });
            window.dispatchEvent(oev);
          } catch (e) {}
        }
        if (motListeners > 0 && (res.accel || res.gyro)) {
          try {
            const mev = new DeviceMotionEvent("devicemotion", {
              accelerationIncludingGravity: res.accel || { x: null, y: null, z: null },
              rotationRate: res.gyro || { alpha: null, beta: null, gamma: null },
              interval: 250
            });
            window.dispatchEvent(mev);
          } catch (e) {}
        }
      }
      if (!sensorsBlocked && (oriListeners > 0 || motListeners > 0)) {
        motionTimer = setTimeout(motionTick, 250);
      }
    }

    function maybeStartMotionLoop() {
      if (sensorsBlocked || motionTimer !== null) return;
      if (oriListeners > 0 || motListeners > 0) {
        motionTimer = setTimeout(motionTick, 50);
      }
    }

    const origAdd = window.addEventListener.bind(window);
    const origRem = window.removeEventListener.bind(window);
    const wrappedOnce = new WeakMap();
    window.addEventListener = function (type, listener, opts) {
      const kind = SENSOR_EVENTS[String(type || "").toLowerCase()];
      if (kind && listener) {
        const isOnce = !!(opts && typeof opts === "object" && opts.once);
        if (kind === "ori") oriListeners++;
        else motListeners++;
        maybeStartMotionLoop();
        if (isOnce && typeof listener === "function") {
          const proxy = function () {
            if (kind === "ori") oriListeners = Math.max(0, oriListeners - 1);
            else motListeners = Math.max(0, motListeners - 1);
            if (oriListeners === 0 && motListeners === 0) stopMotionLoop();
            return listener.apply(this, arguments);
          };
          wrappedOnce.set(listener, proxy);
          return origAdd(type, proxy, opts);
        }
      }
      return origAdd(type, listener, opts);
    };
    window.removeEventListener = function (type, listener, opts) {
      const kind = SENSOR_EVENTS[String(type || "").toLowerCase()];
      if (kind && listener) {
        if (kind === "ori") oriListeners = Math.max(0, oriListeners - 1);
        else motListeners = Math.max(0, motListeners - 1);
        if (oriListeners === 0 && motListeners === 0) stopMotionLoop();
        const proxy = typeof listener === "function" ? wrappedOnce.get(listener) : null;
        if (proxy) {
          wrappedOnce.delete(listener);
          return origRem(type, proxy, opts);
        }
      }
      return origRem(type, listener, opts);
    };
    origAdd("pagehide", stopMotionLoop);
  }

  // === Zero-Overhead Video Autoplay Blocker (Exempt: Facebook & TikTok) ===
  // Blocks muted & unmuted programmatic video autoplay (e.g. Reddit feeds, news sites) to save CPU/battery
  // and keep software scrolling smooth, while allowing explicit user taps and exempting Facebook & TikTok.
  (function installVideoAutoplayBlocker() {
    function isAutoplayExemptHost(host) {
      const h = String(host || "").toLowerCase();
      return /(?:^|\.)(?:facebook\.com|fb\.com|fb\.watch|tiktok\.com)$/.test(h);
    }

    let curHost = "";
    try { curHost = window.location.hostname || ""; } catch (e) {}
    if (isAutoplayExemptHost(curHost)) return;
    try {
      if (window.top && window.top !== window && document.referrer) {
        const refHost = new URL(document.referrer).hostname || "";
        if (isAutoplayExemptHost(refHost)) return;
      }
    } catch (e) {}

    if (typeof HTMLMediaElement === "undefined" || !HTMLMediaElement.prototype) return;

    const proto = HTMLMediaElement.prototype;
    const origPlay = proto.play;
    const origPause = proto.pause;
    if (typeof origPlay !== "function") return;

    let lastUserGestureTs = 0;
    const GESTURE_WINDOW_MS = 2200;

    function markUserGesture() {
      lastUserGestureTs = Date.now();
    }

    // Use click + keydown only (passive, capture) so scroll swipes never accidentally unlock video autoplay
    document.addEventListener("click", markUserGesture, { capture: true, passive: true });
    document.addEventListener("keydown", markUserGesture, { capture: true, passive: true });

    function isGestureActive(el) {
      return !!(el && el.__twUserAllowedPlay) || (Date.now() - lastUserGestureTs) <= GESTURE_WINDOW_MS;
    }

    // Prevent JS from re-enabling autoplay property or attribute on <video>
    try {
      const apDesc = Object.getOwnPropertyDescriptor(proto, "autoplay");
      if (apDesc && apDesc.configurable) {
        Object.defineProperty(proto, "autoplay", {
          configurable: true,
          enumerable: apDesc.enumerable,
          get: function () {
            if (this && this.tagName === "VIDEO") return false;
            return apDesc.get ? apDesc.get.call(this) : false;
          },
          set: function (val) {
            if (this && this.tagName === "VIDEO") return;
            if (apDesc.set) apDesc.set.call(this, val);
          }
        });
      }
    } catch (e) {}

    try {
      const origSetAttr = Element.prototype.setAttribute;
      if (typeof origSetAttr === "function") {
        Element.prototype.setAttribute = function (name, value) {
          if (this && this.tagName === "VIDEO" && typeof name === "string" && name.toLowerCase() === "autoplay") {
            return;
          }
          return origSetAttr.call(this, name, value);
        };
      }
    } catch (e) {}

    proto.play = function () {
      if (this && this.tagName === "VIDEO") {
        if (!isGestureActive(this)) {
          try {
            if (this.hasAttribute && this.hasAttribute("autoplay")) {
              this.removeAttribute("autoplay");
            }
            if (!this.preload || this.preload === "auto") {
              this.preload = "metadata";
            }
          } catch (e) {}
          return Promise.reject(new DOMException("Autoplay blocked by Tech-Web", "NotAllowedError"));
        }
        try { this.__twUserAllowedPlay = true; } catch (e) {}
      }
      return origPlay.apply(this, arguments);
    };

    // Catch declarative HTML <video autoplay> without polling or MutationObserver
    document.addEventListener("play", function (ev) {
      const t = ev && ev.target;
      if (!t || t.tagName !== "VIDEO") return;
      if (!isGestureActive(t)) {
        try {
          if (t.hasAttribute && t.hasAttribute("autoplay")) {
            t.removeAttribute("autoplay");
          }
          if (typeof origPause === "function") {
            origPause.call(t);
          } else if (typeof t.pause === "function") {
            t.pause();
          }
        } catch (e) {}
      } else {
        try { t.__twUserAllowedPlay = true; } catch (e) {}
      }
    }, { capture: true, passive: true });
  })();
})();
