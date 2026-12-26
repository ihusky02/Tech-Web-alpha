import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5
import "i18n.js" as I18n
import "pages"
import "cover"

ApplicationWindow {
    id: appWindow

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
    property string latestVersion: ""
    property string latestTag: ""
    property string latestNotes: ""
    property string latestDownloadUrl: ""
    property string latestSha256Url: ""
    property string latestHtmlUrl: "https://github.com/ihusky02/Tech-Web/releases"
    property bool updateChecking: false
    property bool updateInstalling: false
    property string updateStatusText: ""
    property bool updateInstalledNeedsRestart: false

    signal dataRefreshed()
    signal toastMessage(string text)
    signal drmProbeDone(var result)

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
                    appWindow.engineSizeMb = res.sizeMb || 0
                    appWindow.engineProgressText = ""
                    appWindow.toastMessage(appWindow.trFmt("engine_ready", { ver: appWindow.engineVersion }))
                } else {
                    appWindow.engineProgressText = (res && res.error) ? res.error : "Install failed"
                    appWindow.toastMessage(appWindow.engineProgressText)
                }
                appWindow.dataRefreshed()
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
                appWindow.latestVersion = res.latestVersion || appWindow.appVersion
                appWindow.latestTag = res.tag || ""
                appWindow.latestNotes = res.notes || ""
                appWindow.latestDownloadUrl = res.downloadUrl || ""
                appWindow.latestSha256Url = res.sha256Url || ""
                if (res.htmlUrl) appWindow.latestHtmlUrl = res.htmlUrl
                if (!res.ok) {
                    appWindow.updateStatusText = appWindow.trFmt("update_check_failed", { err: res.error || "network" })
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
        callBackend("launch_url", [url || "https://duckduckgo.com", webappId || "", title || "Tech-Web", ua || ""], function(res) {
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
        callBackend("install_update", [latestDownloadUrl, latestSha256Url, latestVersion])
    }

    Component.onCompleted: py.ensureLoaded()

    Timer {
        interval: 6000
        running: true
        repeat: false
        onTriggered: appWindow.checkForUpdates(false)
    }
}
