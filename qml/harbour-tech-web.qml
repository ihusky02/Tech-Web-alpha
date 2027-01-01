// Root Sailfish Silica ApplicationWindow for Tech-Web's hub, onboarding, and settings UI.
// Hosts global reactive state, user-space runtime QML probing, and the PyOtherSide backend bridge.
import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5
import "i18n.js" as I18n
import "pages"
import "cover"

ApplicationWindow {
    id: appWindow

    // === Global Application, Hardware, Sync, DRM & Updater State ===
    // Stores reactive state shared across all Silica pages plus first-run onboarding triggers.
    // Immutable Tech Suite package identifier — DO NOT CHANGE across releases
    readonly property string techAppId: "tech.web.com.pl"
    property string appVersion: "0.1.0"
    property string uiLang: I18n.detectLang(Qt.locale().name)

    property bool backendLoaded: false
    property var _pendingCalls: []

    // Engine & Hardware state
    property bool engineInstalled: false
    property bool engineInstalling: false
    property string engineVersion: ""
    property int engineSizeMb: 0
    property string engineProgressText: ""
    property var hwProfile: ({
        gpuModel: "Detecting...",
        driver: "",
        ramTotalMb: 0,
        ramAvailMb: 0,
        screenWidth: Screen.width,
        screenHeight: Screen.height,
        scaleFactor: 2.5,
        preferredMode: "auto",
        effectiveMode: "safe_gles",
        defaultUa: "mobile",
        hasQt5Compositor: false,
        hasUserNs: false
    })

    // Sync & Vault summary
    property bool vaultUnlocked: false
    property bool syncConnected: false
    property string lastSyncText: ""

    // Default Search Engine state (Google listed first)
    property string searchEngineId: "google"
    property string searchEngineName: "Google"
    property string searchEngineHomeUrl: "https://www.google.com"
    property bool searchEngineConfigured: true
    property var searchEnginesList: []

    // Parental Control & Active Profile state (configured in Settings -> System -> TechApps -> Tech-Web)
    property var parentalStatus: ({
        setupCompleted: true,
        activeProfile: "adult",
        isChild: false,
        pinConfigured: false,
        unreadBypassCount: 0,
        tamperDetected: false
    })
    property bool _firstRunPrompted: false
    property bool _parentalLoaded: false
    property bool _searchLoaded: false

    function maybePromptFirstRun() {
        if (_firstRunPrompted || !_parentalLoaded || !_searchLoaded) return
        if (!parentalStatus.setupCompleted) {
            _firstRunPrompted = true
            pageStack.push(appWindow.pageUrl("pages/FirstRunProfilePage.qml"), {
                "searchOnlyMode": false
            })
        } else if (!parentalStatus.isChild && !searchEngineConfigured) {
            _firstRunPrompted = true
            pageStack.push(appWindow.pageUrl("pages/FirstRunProfilePage.qml"), {
                "searchOnlyMode": true
            })
        }
    }

    // Widevine DRM (L3, Sandboxed, Opt-In) state
    property bool drmInstalling: false
    property int drmProgressPercent: 0
    property string drmProgressText: ""
    property var drmStatus: ({
        installed: false,
        enabled: false,
        version: "",
        chromeVersion: "",
        cdmSha256: "",
        sizeMb: 0,
        securityLevel: "",
        arch: "linux_arm64"
    })

    // GitHub Auto-Updater state
    property bool updateAvailable: false
    property bool updateIsChannelSwitch: false
    property string latestVersion: ""
    property string latestTag: ""
    property string latestNotes: ""
    property string latestDownloadUrl: ""
    property string latestSha256Url: ""
    property string latestSigUrl: ""
    property string latestHtmlUrl: "https://github.com/ihusky02/Tech-Web/releases"
    property bool updateChecking: false
    property bool updateInstalling: false
    property string updateStatusText: ""
    property bool updateInstalledNeedsRestart: false

    // Chromium Engine Security Update / Debian 13 (trixie) state
    property string engineSuite: ""
    property string enginePkgVersion: ""
    property bool engineNeedsMigration: false
    property bool engineUpdateChecking: false
    property bool engineUpdateAvailable: false
    property string engineCandidatePkg: ""
    property string engineUpdateStatusText: ""

    signal dataRefreshed()
    signal toastMessage(string text)
    signal drmProbeDone(var result)

    // === Localization, User-Runtime Override & Window Pages ===
    // Exposes translation helpers and probes ~/.local/share/harbour-tech-web/runtime/qml for OTA updates.
    function tr(key) {
        return I18n.tr(uiLang, key)
    }

    function trFmt(key, params) {
        return I18n.trFmt(uiLang, key, params)
    }

    property string _userRuntimeQml: "file://" + StandardPaths.genericData + "/harbour-tech-web/runtime/qml/"
    property bool useUserRuntime: false

    function pageUrl(relPath) {
        return useUserRuntime ? (_userRuntimeQml + relPath) : Qt.resolvedUrl(relPath)
    }

    Loader {
        id: runtimeProbe
        visible: false
        width: 0
        height: 0
        source: appWindow._userRuntimeQml + "RuntimeMarker.qml"
        onStatusChanged: {
            if (status === Loader.Ready) {
                appWindow.useUserRuntime = true
                if (item && item.runtimeVersion) appWindow.appVersion = item.runtimeVersion
                source = ""
            } else if (status === Loader.Error) {
                appWindow.useUserRuntime = false
            }
        }
    }

    initialPage: Component { MainPage {} }
    cover: Component { CoverPage {} }
    allowedOrientations: defaultAllowedOrientations

    // === PyOtherSide Python Backend & Signal Handlers ===
    // Loads techweb_backend.py, subscribes to async engine/DRM/update progress events, and queues startup calls.
    Python {
        id: py
        property bool initialized: false

        function ensureLoaded(cb) {
            if (appWindow.backendLoaded) {
                if (cb) cb()
                return
            }
            if (cb) appWindow._pendingCalls.push(cb)
            if (initialized) return
            initialized = true

            var userPy = StandardPaths.genericData + "/harbour-tech-web/runtime/python"
            addImportPath(userPy)
            var relUrl = Qt.resolvedUrl("../python").toString()
            var relPath = relUrl.indexOf("file://") === 0 ? relUrl.slice(7) : relUrl
            addImportPath(relPath)
            addImportPath("/usr/share/harbour-tech-web/python")

            setHandler("engineInstallProgress", function(p) {
                if (p && p.message) appWindow.engineProgressText = p.message
            })

            setHandler("engineInstallFinished", function(res) {
                appWindow.engineInstalling = false
                if (res && res.ok) {
                    appWindow.engineInstalled = true
                    appWindow.engineVersion = res.version || "Chromium"
                    if (res.suite) appWindow.engineSuite = res.suite
                    if (res.pkgVersion) appWindow.enginePkgVersion = res.pkgVersion
                    appWindow.engineNeedsMigration = (appWindow.engineSuite && appWindow.engineSuite !== "trixie")
                    appWindow.engineUpdateAvailable = false
                    appWindow.engineSizeMb = res.sizeMb || 0
                    appWindow.engineProgressText = ""
                    appWindow.engineUpdateStatusText = "Silnik zaktualizowany: " + appWindow.engineVersion
                    appWindow.toastMessage(appWindow.trFmt("engine_ready", { ver: appWindow.engineVersion }))
                } else {
                    appWindow.engineProgressText = (res && res.error) ? res.error : "Install failed"
                    appWindow.engineUpdateStatusText = appWindow.engineProgressText
                    appWindow.toastMessage(appWindow.engineProgressText)
                }
                appWindow.dataRefreshed()
            })

            setHandler("engineUpdateCheckFinished", function(res) {
                appWindow.engineUpdateChecking = false
                if (!res) return
                if (res.suite) appWindow.engineSuite = res.suite
                if (res.installedPkg) appWindow.enginePkgVersion = res.installedPkg
                appWindow.engineNeedsMigration = !!res.needsSuiteMigration
                appWindow.engineUpdateAvailable = !!res.updateAvailable
                appWindow.engineCandidatePkg = res.candidatePkg || ""
                if (!res.ok) {
                    appWindow.engineUpdateStatusText = "Błąd sprawdzania silnika: " + (res.error || "sieć")
                } else if (res.needsSuiteMigration) {
                    appWindow.engineUpdateStatusText = "Dostępna migracja Debian " + (res.suite || "bookworm") + " → Debian 13 (trixie) z poprawkami bezpieczeństwa Chromium" + (res.candidatePkg ? " (" + res.candidatePkg + ")" : "")
                } else if (res.updateAvailable) {
                    appWindow.engineUpdateStatusText = "Dostępna aktualizacja bezpieczeństwa Chromium: " + res.candidatePkg
                } else {
                    appWindow.engineUpdateStatusText = "Silnik Chromium jest aktualny (" + (res.installedPkg || appWindow.engineVersion) + ", Debian " + (res.suite || "trixie") + ")"
                }
            })

            setHandler("drmInstallProgress", function(p) {
                if (!p) return
                appWindow.drmInstalling = true
                if (p.percent !== undefined) appWindow.drmProgressPercent = Number(p.percent) || 0
                if (p.message) appWindow.drmProgressText = String(p.message)
            })

            setHandler("drmInstallFinished", function(res) {
                appWindow.drmInstalling = false
                appWindow.drmProgressPercent = 0
                if (res && res.status) appWindow.drmStatus = res.status
                if (res && res.ok) {
                    appWindow.drmProgressText = ""
                    appWindow.toastMessage(appWindow.trFmt("drm_active", { ver: (res.status && res.status.version) ? res.status.version : "Widevine" }))
                } else {
                    appWindow.drmProgressText = (res && res.error) ? String(res.error) : "DRM install failed"
                    appWindow.toastMessage(appWindow.drmProgressText)
                }
                appWindow.dataRefreshed()
            })

            setHandler("drmProbeFinished", function(res) {
                appWindow.drmProbeDone(res)
            })

            setHandler("updateCheckFinished", function(res) {
                appWindow.updateChecking = false
                if (!res) return
                if (res.currentVersion) appWindow.appVersion = res.currentVersion
                appWindow.updateAvailable = !!res.hasUpdate
                appWindow.updateIsChannelSwitch = !!res.channelSwitch
                appWindow.latestVersion = res.latestVersion || appWindow.appVersion
                appWindow.latestTag = res.tag || ""
                appWindow.latestNotes = res.notes || ""
                appWindow.latestDownloadUrl = res.downloadUrl || ""
                appWindow.latestSha256Url = res.sha256Url || ""
                appWindow.latestSigUrl = res.sigUrl || ""
                if (res.htmlUrl) appWindow.latestHtmlUrl = res.htmlUrl
                if (!res.ok) {
                    appWindow.updateStatusText = appWindow.trFmt("update_check_failed", { err: res.error || "network" })
                } else if (res.channelSwitch) {
                    appWindow.updateStatusText = appWindow.trFmt("channel_switch_available", {
                        channel: (res.channel === "alpha" ? "Alpha" : "Stable"),
                        ver: res.latestVersion
                    })
                } else if (res.hasUpdate) {
                    appWindow.updateStatusText = appWindow.trFmt("new_version_available", { ver: res.latestVersion })
                } else {
                    appWindow.updateStatusText = appWindow.trFmt("up_to_date", { ver: appWindow.appVersion })
                }
            })

            setHandler("updateInstallProgress", function(p) {
                if (!p) return
                if (p.stageKey === "downloading") appWindow.updateStatusText = appWindow.tr("stage_downloading")
                else if (p.stageKey === "verifying") appWindow.updateStatusText = appWindow.tr("stage_verifying")
                else if (p.stageKey === "extracting") appWindow.updateStatusText = appWindow.tr("stage_extracting")
            })

            setHandler("updateInstallFinished", function(res) {
                appWindow.updateInstalling = false
                if (res && res.ok) {
                    appWindow.appVersion = res.installedVersion || appWindow.latestVersion
                    appWindow.updateAvailable = false
                    appWindow.updateInstalledNeedsRestart = true
                    appWindow.updateStatusText = appWindow.trFmt("updated_restart", { ver: appWindow.appVersion })
                } else {
                    appWindow.updateStatusText = appWindow.trFmt("update_failed", { err: (res && res.error) ? res.error : "error" })
                }
            })

            importModule("techweb_backend", function() {
                appWindow.backendLoaded = true
                call("techweb_backend.get_current_version", [], function(v) {
                    if (v) appWindow.appVersion = v
                })
                call("techweb_backend.get_system_language", [], function(sysLang) {
                    if (sysLang && appWindow.uiLang === "en" && sysLang !== "en") {
                        appWindow.uiLang = I18n.detectLang(sysLang)
                    }
                })
                appWindow.refreshSystemState()
                call("techweb_backend.consume_start_page", [], function(pg) {
                    if (pg === "updates") {
                        pageStack.push(appWindow.pageUrl("pages/UpdatePage.qml"))
                        appWindow.checkForUpdates(true)
                    } else if (pg === "vault" || pg === "import_export") {
                        pageStack.push(appWindow.pageUrl("pages/BookmarksVaultPage.qml"))
                    }
                })
                var q = appWindow._pendingCalls.slice()
                appWindow._pendingCalls = []
                for (var i = 0; i < q.length; i++) q[i]()
            })
        }

        onError: {
            appWindow.engineInstalling = false
            appWindow.drmInstalling = false
            appWindow.updateChecking = false
            appWindow.updateInstalling = false
            appWindow.toastMessage(traceback)
        }
    }

    // === Backend Facade, Launchers & Auto-Update Triggers ===
    // Refreshes hardware/engine/vault/sync/parental state and starts engine, DRM, browser, or OTA actions.
    function callBackend(fn, args, cb) {
        py.ensureLoaded(function() {
            py.call("techweb_backend." + fn, args || [], cb || function() {})
        })
    }

    function refreshSystemState() {
        callBackend("probe_hardware_profile", [Screen.width, Screen.height, Theme.pixelRatio], function(prof) {
            if (prof && prof.ok) appWindow.hwProfile = prof
        })
        callBackend("get_engine_status", [], function(st) {
            if (!st) return
            appWindow.engineInstalled = !!st.installed
            appWindow.engineInstalling = !!st.installing
            appWindow.engineVersion = st.version || ""
            appWindow.engineSuite = st.suite || ""
            appWindow.enginePkgVersion = st.pkgVersion || ""
            appWindow.engineNeedsMigration = !!st.needsSuiteMigration
            appWindow.engineSizeMb = st.sizeMb || 0
            appWindow.dataRefreshed()
        })
        callBackend("vault_status", [], function(vs) {
            if (vs) appWindow.vaultUnlocked = !!vs.unlocked
        })
        callBackend("get_sync_status", [], function(ss) {
            if (ss) {
                appWindow.syncConnected = !!ss.connected
                appWindow.lastSyncText = ss.lastSyncText || ""
            }
        })
        callBackend("get_drm_status", [], function(ds) {
            if (ds && ds.ok) {
                appWindow.drmStatus = ds
                appWindow.drmInstalling = !!ds.installing
            }
        })
        callBackend("get_search_engine_status", [], function(se) {
            if (se && se.ok) {
                appWindow.searchEngineId = se.engineId || "google"
                appWindow.searchEngineName = se.name || "Google"
                appWindow.searchEngineHomeUrl = se.homeUrl || "https://www.google.com"
                appWindow.searchEngineConfigured = !!se.configured
                if (se.engines && se.engines.length > 0) {
                    appWindow.searchEnginesList = se.engines
                }
            }
            appWindow._searchLoaded = true
            appWindow.maybePromptFirstRun()
        })
        callBackend("get_parental_status", [], function(ps) {
            if (ps && ps.ok) {
                appWindow.parentalStatus = ps
            }
            appWindow._parentalLoaded = true
            appWindow.maybePromptFirstRun()
        })
    }

    function startDrmInstall() {
        if (drmInstalling) return
        drmInstalling = true
        drmProgressPercent = 2
        drmProgressText = tr("drm_installing")
        callBackend("install_widevine_drm", [], function(res) {
            if (res && !res.ok) {
                drmInstalling = false
                drmProgressText = res.error || "DRM install failed"
                toastMessage(drmProgressText)
            }
        })
    }

    function startEngineInstall(force) {
        if (engineInstalling) return
        engineInstalling = true
        engineProgressText = tr("engine_installing")
        callBackend("install_engine", [!!force], function(res) {
            if (res && !res.ok) {
                engineInstalling = false
                engineProgressText = res.error || "Failed"
                toastMessage(engineProgressText)
            }
        })
    }

    Timer {
        id: closeSettingsAfterLaunchTimer
        interval: 350
        repeat: false
        onTriggered: Qt.quit()
    }

    function launchBrowserOrApp(url, webappId, title, ua) {
        if (!engineInstalled) {
            toastMessage(tr("engine_required_toast"))
            return
        }
        toastMessage(trFmt("launching_app", { name: title || "Tech-Web" }))
        callBackend("launch_url", [url || appWindow.searchEngineHomeUrl || "https://www.google.com", webappId || "", title || "Tech-Web", ua || ""], function(res) {
            if (res && !res.ok) {
                toastMessage(res.error || "Launch failed")
            } else {
                // Single-window browser model: close Silica Settings Hub once the browser window is raised
                closeSettingsAfterLaunchTimer.restart()
            }
        })
    }

    function checkForUpdates(force) {
        if (updateChecking || updateInstalling) return
        if (force) {
            updateChecking = true
            updateStatusText = tr("checking_updates")
        }
        callBackend("check_update", [!!force])
    }

    function installLatestUpdate() {
        if (updateInstalling || !latestDownloadUrl) return
        updateInstalling = true
        updateStatusText = tr("starting_download")
        callBackend("install_update", [latestDownloadUrl, latestSha256Url, latestVersion, latestSigUrl])
    }

    Component.onCompleted: py.ensureLoaded()

    Timer {
        interval: 6000
        running: true
        repeat: false
        onTriggered: appWindow.checkForUpdates(false)
    }
}
