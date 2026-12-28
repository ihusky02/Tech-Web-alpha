<p align="center">
  <img src="icons/harbour-tech-web-512.png" alt="Tech-Web Icon" width="128" />
</p>

<h1 align="center">Tech-Web (Alpha)</h1>

<p align="center">
  <strong>Adaptive Chromium Browser &amp; Shared WebApp/PWA Engine for Sailfish OS — Alpha Test Channel</strong><br/>
  Touch-First Mobile Shell &bull; Unprivileged Chromium Ozone-Wayland Runtime &bull; Shared WebApp Launcher &bull; E2EE Google Drive Sync &bull; GitHub Auto-Update
</p>

> **Alpha Channel Notice (`v0.2.8-alpha.3`):** This repository hosts early test builds and critical engineering work for **Tech-Web**. For verified stable releases, see [ihusky02/Tech-Web](https://github.com/ihusky02/Tech-Web).

> [!IMPORTANT]
> ### Critical Fixes in `v0.2.8-alpha.3` — Background Chromium & Battery Drain Prevention
> - **Guaranteed Clean Window Shutdown (`hostWin.onClosing`):** Added an explicit `onClosing` handler in `techweb-compositor.qml` that forwards `sendClose()` to Chromium and invokes `Qt.quit()`. Previously, closing the app card in Sailfish OS Lipstick could hide the window while leaving `harbour-tech-web-view` (`WaylandCompositor`) and Chromium alive invisibly in the background.
> - **Zero-Polling Compositor Exit Watcher & Full Mount-Namespace Process Teardown (`techweb-launch.sh`):** Replaced passive `wait "$CHROME_PID"` tracking with a zero-polling compositor watcher and full per-session mount-namespace (`unshare -m` / `/proc/<pid>/ns/mnt`) cleanup (`SIGTERM` with 2 s graceful profile flush -> `SIGKILL`). Closing Tech-Web now deterministically terminates **100% of Chromium child processes** (browser, zygote, GPU, AudioService, renderers, and reparented `chrome_crashpad_handler`) without touching any other profile or Tech Suite app.
> - **GPU Crash-Fallback Guard:** Prevented early-exit GPU fallback (`accelerated -> safe_gles -> software`) from relaunching Chromium after the compositor window has already been closed by the user.

<p align="center">
  <img src="screenshots/tech-web-sailfish.png" alt="Tech-Web browsing YouTube on Sailfish OS" width="280" />
  &nbsp;&nbsp;&nbsp;
  <img src="screenshots/tech-web-keyboard.png" alt="Tech-Web bottom address dock and built-in touch keyboard" width="280" />
</p>

---

## Overview

Built exclusively for Sailfish OS, **Tech-Web** (`harbour-tech-web`) is a modern web browser powered by an adaptive Chromium engine designed to handle today's demanding web standards without compromise. Beyond everyday browsing, it serves as a shared rendering engine for isolated Progressive Web Apps such as YouTube Music, letting them launch directly from the Sailfish app grid with their own icons and sessions. At startup, Tech-Web automatically inspects the device's screen geometry, available memory, and GPU driver capabilities, stepping smoothly between hardware-accelerated rendering, safe GLES, and software fallback to stay responsive across different hardware. Security and privacy sit at the core of the experience, combining process isolation with an end-to-end encrypted local password vault and bookmark store. With a lightweight Chrome companion extension, users can seamlessly keep their bookmarks and passwords synchronized across devices through their own encrypted Google Drive app folder. Finally, built-in GitHub Releases integration ensures Tech-Web stays up to date automatically whenever a new version tag is published.

## Key Features

- **Modern Sandboxed Chromium Ozone-Wayland Engine without Android or Flatpak:** Runs an up-to-date Debian `aarch64` Chromium runtime inside an unprivileged `pivot_root` user-namespace container (`unshare`) with Chromium's real multi-process Linux sandbox enabled (no `--no-sandbox`, no `--test-type`, and no `--remote-debugging-port`), bridging cleanly to Sailfish OS Lipstick via a lightweight Qt 5.15 `XdgShell` compositor, native PulseAudio, and D-Bus session bus (MPRIS2 media controls).
- **Verified, Opt-In Widevine DRM (L3) Support:** Enables streaming services such as YouTube Music, Spotify Web, Netflix, Disney+, and regional VOD platforms without redistributing proprietary binaries. On user opt-in, Tech-Web downloads Google's official signed Chrome ARM64 package from `dl.google.com`, cryptographically verifies `InRelease -> Packages -> SHA-256`, extracts only `WidevineCdm/` (zero scripts), validates the `aarch64` ELF binary, mounts it read-only inside Chromium's CDM sandbox, and offers a one-tap privacy kill-switch plus a live EME & codec self-test.
- **Gesture-First, One-Handed Mobile Interface:** Strips away desktop browser chrome and arrow buttons in favor of a full-screen web viewport with a wide, swipeable bottom address bar (swipe right for Back, left for Forward, up for Tabs & Bookmarks), passive two-finger page navigation gestures that never clash with Sailfish OS edge swipes, and a one-handed Silica home hub.
- **Built-in Touch Keyboard with Live Typing, Polish Diacritics & Hardened SMS OTP Autofill:** Includes a lazy-loaded, zero-dependency QML touch keyboard (`QWERTY`, symbols, and 280 ms long-press Polish diacritics `ą ć ę ł ń ó ś ź ż`) that streams text directly into web inputs (including Shadow DOM fields on YouTube / YouTube Music) and integrates securely with **FishMessage** for one-tap 4–8 digit SMS verification code autofill.
- **Unified WebApp / PWA Runtime & Automatic System Language:** Launch **YouTube Music**, YouTube, GitHub, Google Drive, or any custom web app from the hub or Sailfish App Grid while sharing your authenticated browser session—sign in to Google once and it works everywhere without spawning duplicate browser instances. Websites automatically follow your Sailfish OS system language via synchronized locale and `Accept-Language` settings.
- **Native Ad & Tracker Blocking + Lightweight Footprint:** Pairs a built-in Manifest V3 `declarativeNetRequest` third-party ad/tracker blocker with `--process-per-site` isolation tuning, in-RAM `/dev/shm` and `/tmp` backing, and an event-driven UI bridge (`/ui/events`) to keep memory and process count low on mobile hardware.
- **Adaptive Hardware, GPU & Screen Profiler:** Inspects the device's GPU (`Adreno` / `KGSL` / `DRM` / `Vulkan`), RAM tier, and display resolution to pick optimal DPI scaling, 2× Retina rendering with hardware GPU upscaling for smooth scrolling, multi-threaded rasterization, and automatic crash fallback.
- **End-to-End Encrypted Google Drive Sync + Chrome MV3 Companion:** Combines a local **AES-256-GCM + PBKDF2-SHA256** (600,000 iterations, OWASP-compliant, backward-compatible with legacy 250k vaults) encrypted password vault and bookmark store with a Manifest V3 Chrome extension in [`chrome-extension/`](chrome-extension/) syncing via your private Google Drive `appDataFolder`, plus Chrome CSV password import.
- **GitHub Releases Auto-Updater (Stable & Alpha Channels):** Checks `ihusky02/Tech-Web` (or `ihusky02/Tech-Web-alpha` when opted into the Alpha channel) for new version tags, verifies SHA-256 checksums, and atomically updates the QML, Python, and engine scripts without root.
- **Unified Sailfish OS Settings (`Settings → System → TechApps`):** Automatically deploys the shared, pluggable **TechApps** System Settings hub (complete with a custom Ambience-aware Sailfish Silica microchip icon) and registers Tech-Web's dedicated settings page for GPU mode, UI scaling, User-Agent, Widevine DRM, default site permissions, and update channel.
- **Complete Clean Uninstaller ([`uninstall.sh`](uninstall.sh)):** One-command clean removal of all Tech-Web system files, TechApps plugin, generated WebApp shortcuts, profiles, password vault, Chromium engine, and cache, with an optional `--keep-data` mode.

## Unified Sailfish OS Settings (`Settings → System → TechApps`)

All apps in the Tech suite share a single, modular Sailfish OS System Settings hub instead of cluttering Settings with separate top-level entries for each application.

- **Works regardless of installation order:** Whichever Tech app you install first (**Tech-Web**, **Tech-Calendar**, **Tech-Music**, or future Tech apps), its installer automatically deploys the shared **Settings → System → TechApps** hub (`HUB_VERSION`-guarded so older packages never downgrade a newer hub).
- **Automatic plug-in registration:** Every Tech app registers its own drop-in manifest and dedicated Silica settings page inside `/usr/share/techapps-settings/apps.d/`. Installing another Tech app automatically plugs it into the same **TechApps** hub with its own card, version badge, live status summary, and app-specific settings page.

## Installation on Sailfish OS

1. Install the Qt 5.15 Wayland compositor bridge from **Sailfish OS:Chum** (run in Terminal on the phone):
```bash
devel-su zypper install opt-qt5-qtwayland opt-qt5-qtdeclarative-tools
```

2. Install Tech-Web directly on your Sailfish OS phone (recommended):
```bash
git clone https://github.com/ihusky02/Tech-Web.git
cd Tech-Web
devel-su sh install.sh
```

Or deploy from a computer over SSH (USB `192.168.2.15` or Wi-Fi):
```bash
git clone https://github.com/ihusky02/Tech-Web.git
cd Tech-Web
sh install.sh defaultuser@192.168.2.15
```
*(Always use `defaultuser@` — or `nemo@` on older upgraded devices — rather than `root@`, because Sailfish OS disables direct root password SSH login by default. The installer automatically elevates with `devel-su` on the device.)*

3. Open **Tech-Web** from the Sailfish OS App Grid and tap **Install Chromium engine**.

## Complete Uninstall (`uninstall.sh`)

Every installation includes a built-in clean uninstaller ([`uninstall.sh`](uninstall.sh)) installed to `/usr/share/harbour-tech-web/uninstall.sh`. By default it stops running Tech-Web processes and removes **everything** — system files, launcher symlink, desktop entries, icons, the TechApps Settings plugin (plus the shared TechApps hub if no other TechApps remain), generated WebApp shortcuts (`~/.local/share/applications/techweb-app-*.desktop`), and all per-user profiles, bookmarks, encrypted password vault, Parental Control database, Chromium engine, Widevine CDM, config, and cache.

> **Note:** Tech-Music and Tech-Tok share Tech-Web's Chromium engine directory (`~/.local/share/harbour-tech-web/engine`). Pass `--keep-data` if you want to remove only Tech-Web's system files while keeping profiles and the shared Chromium engine intact.

```bash
# Complete clean uninstall directly on Sailfish OS (removes app + all user data/profiles/engine/cache):
devel-su sh /usr/share/harbour-tech-web/uninstall.sh

# Or from the cloned repository (local or remote over SSH):
devel-su sh uninstall.sh
sh uninstall.sh defaultuser@192.168.2.15

# Remove only system files while keeping profiles, bookmarks, and the Chromium engine:
devel-su sh /usr/share/harbour-tech-web/uninstall.sh --keep-data
```

## Chrome Sync Companion Extension

1. Open `chrome://extensions` in desktop Google Chrome and enable **Developer mode**.
2. Click **Load unpacked** and select [`chrome-extension/`](chrome-extension/).
3. Configure your Google OAuth Client ID (with the `drive.appdata` scope) in both `chrome-extension/manifest.json` and **Tech-Web → Google Drive Sync**, unlock both with the same master password, and sync.

## Built with AI & Vibe Coding

**Tech-Web** is actively developed through human-guided **vibe coding** powered by artificial intelligence — specifically **Antigravity**, the agentic AI assistant by Google DeepMind. Architecture, iterative feature design, debugging, and live hardware testing on Sailfish OS are carried out collaboratively between the project author and AI, with every release tested directly on real hardware before shipping.

## License

Licensed under **GPL-3.0-or-later** — see [`LICENSE`](LICENSE).
