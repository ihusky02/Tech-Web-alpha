// SPDX-License-Identifier: GPL-3.0-or-later
// Touch-first Qt 5.15 Wayland XdgShell compositor hosting Tech-Web's Chromium browser shell,
// thumb navigation bar, action drawer, bookmarks manager, Guardian PIN keypad, and Maliit IM integration.
import QtQuick 2.12
import QtQuick.Window 2.12
import QtWayland.Compositor 1.3

WaylandCompositor {
    id: compositor

    // === Compositor Configuration & Shared UI State ===
    // Holds runtime parameters injected by techweb-launch.sh, localization helper, and reactive UI flags.
    // Immutable Tech Suite package identifier — DO NOT CHANGE across releases
    readonly property string techAppId: "tech.web.com.pl"
    socketName: "wayland-techweb"
    property int uiScale: 3
    property int renderScale: 2
    property int bridgePort: 19222
    property string bridgeToken: ""
    property bool isWebApp: false
    property bool isChildProfile: false
    property string uiLang: "en"
    property string viewportMode: "mobile"
    property string initialTitle: "Tech-Web"
    property string initialUrl: "https://www.google.com"

    function t(plStr, enStr, deStr, frStr, esStr) {
        var lang = String(uiLang || Qt.locale().name || "en").slice(0, 2).toLowerCase()
        if (lang === "pl") return plStr
        if (lang === "de" && deStr) return deStr
        if (lang === "fr" && frStr) return frStr
        if (lang === "es" && esStr) return esStr
        return enStr
    }

    // 6-digit Guardian PIN modal state (for Child -> Adult switch inside browser shell)
    property bool pinModalOpen: false
    property string pinDigits: ""
    property string pinErrorMsg: ""
    property int pinLockoutSec: 0
    property bool pinBusy: false

    // Live browser state synced from local CDP bridge
    property string currentUrl: initialUrl
    property string currentTitle: initialTitle
    property bool canGoBack: false
    property bool canGoForward: false
    property var openTabs: []
    property var savedBookmarks: [
        { "id": "bm_google", "title": "Google", "url": "https://www.google.com", "folder": "" },
        { "id": "bm_ytm", "title": "YouTube Music", "url": "https://music.youtube.com", "folder": "" },
        { "id": "bm_sfos", "title": "Sailfish OS Forum", "url": "https://forum.sailfishos.org", "folder": "" },
        { "id": "bm_gh", "title": "GitHub", "url": "https://github.com", "folder": "" }
    ]
    property var bookmarkFolders: []
    property var rootBookmarks: savedBookmarks
    property var folderBookmarks: ({})
    property bool bookmarksReadOnly: false
    property bool bookmarksSheetOpen: false
    property string activeBookmarkFolder: ""
    property string bmFormMode: ""
    property string bmInputTarget: ""
    property string bmFolderNameInput: ""
    property string bmPageTitleInput: ""
    property string bmPageUrlInput: ""
    property string bmPageFolderChoice: ""
    property var bmMoveTarget: null
    property string bmStatusToast: ""
    property bool bmPendingSaveAfterNewFolder: false

    // Long-press Page Actions modal state (Copy / Add to Bookmarks)
    property bool pageActionOpen: false
    property string pageActionUrl: ""
    property string pageActionTitle: ""
    property string pageActionBookmarkId: ""
    property int lastLongPressSeq: 0
    property string quickToastText: ""

    // Native Sailfish OS Maliit keyboard bridge state (replaces custom QML keyboard on Sailfish OS)
    property bool nativeImAvailable: true
    property bool nativeImVisible: false
    property int nativeImHeight: 0
    property int lastImEventSeq: 0
    property bool urlReplaceOnNextType: false

    onAddressSheetOpenChanged: syncNativeKeyboard()
    onWebInputOpenChanged: syncNativeKeyboard()
    onBmInputTargetChanged: syncNativeKeyboard()
    onBookmarksSheetOpenChanged: {
        if (!bookmarksSheetOpen) bmInputTarget = ""
        syncNativeKeyboard()
    }

    property var activeToplevel: null
    property var activeShellItem: null
    property int openPopupCount: 0
    property bool addressSheetOpen: false
    property bool webInputOpen: false
    property bool drawerOpen: false
    property bool quickMenuOpen: false
    property bool historySheetOpen: false
    property var historyItems: []
    property bool historyReadOnly: false
    property bool importExportSheetOpen: false
    property var importCandidates: []
    property string importExportToast: ""
    property bool importExportBusy: false
    property bool webAppBarCollapsed: false
    property bool lastWebInputFocused: false
    property string activeFieldPlaceholder: ""
    property bool activeFieldIsPassword: false
    property int lastRaiseSeq: 0
    property int lastUiVer: 0
    property string pendingOtpCode: ""
    property string pendingOtpSender: ""
    property string pendingCalTitle: ""
    property string pendingCalSub: ""
    property bool updateAvailable: false
    property string updateLatestVersion: ""
    property string updateChannel: "stable"
    property bool updateBannerDismissed: false
    property string gesturePreview: ""

    // === Bridge HTTP Client, Event Long-Poll & Maliit Input Sync ===
    // Communicates with techweb-control-bridge.py, applies long-polled snapshots, and routes Maliit IM events.
    function displayHost(u) {
        if (!u) return currentTitle || "Tech-Web"
        var m = u.match(/^[a-zA-Z]+:\/\/([^\/?#]+)/)
        if (m && m[1]) {
            return m[1].replace(/^www\./, "")
        }
        return u
    }

    function bridgeRequest(method, path, payload, cb) {
        if (bridgePort <= 0) return
        var xhr = new XMLHttpRequest()
        xhr.open(method, "http://127.0.0.1:" + bridgePort + path, true)
        xhr.setRequestHeader("Content-Type", "application/json")
        if (bridgeToken && bridgeToken.length > 0) {
            xhr.setRequestHeader("X-TechWeb-Token", bridgeToken)
        }
        xhr.onreadystatechange = function() {
            if (xhr.readyState === XMLHttpRequest.DONE) {
                if (cb) {
                    try {
                        cb(JSON.parse(xhr.responseText || "{}"))
                    } catch (e) {
                        cb({ "ok": false })
                    }
                }
            }
        }
        xhr.send(payload ? JSON.stringify(payload) : null)
    }

    function applySnapshot(snap) {
        if (!snap || !snap.ok) return
        if (snap.ver) compositor.lastUiVer = snap.ver
        var st = snap.state
        if (st && st.ok) {
            if (st.url) compositor.currentUrl = st.url
            if (st.title) compositor.currentTitle = st.title
            compositor.canGoBack = !!st.canGoBack
            compositor.canGoForward = !!st.canGoForward
            if (st.tabs) compositor.openTabs = st.tabs
            if (st.raiseSeq && st.raiseSeq > compositor.lastRaiseSeq) {
                compositor.lastRaiseSeq = st.raiseSeq
                hostWin.visible = false
                raiseShowTimer.restart()
            }
        }
        var fc = snap.focus
        if (fc && fc.ok && !addressSheetOpen && !drawerOpen) {
            var nowFocused = !!fc.focused
            if (nowFocused && !compositor.lastWebInputFocused && !compositor.webInputOpen) {
                compositor.activeFieldPlaceholder = fc.placeholder || ""
                compositor.activeFieldIsPassword = !!fc.isPassword
                compositor.webInputOpen = true
            }
            compositor.lastWebInputFocused = nowFocused
        }
        var otp = snap.otp
        if (otp && otp.ok && otp.hasOtp && otp.code && /^[0-9]{4,8}$/.test(String(otp.code))) {
            compositor.pendingOtpCode = String(otp.code)
            compositor.pendingOtpSender = String(otp.sender || "SMS")
        } else {
            compositor.pendingOtpCode = ""
            compositor.pendingOtpSender = ""
        }
        var cal = snap.calendar
        if (cal && cal.ok && cal.hasEvent && cal.title) {
            compositor.pendingCalTitle = String(cal.title)
            compositor.pendingCalSub = String(cal.sub || "")
        } else {
            compositor.pendingCalTitle = ""
            compositor.pendingCalSub = ""
        }
        var upd = snap.update
        if (upd && upd.ok) {
            compositor.updateAvailable = !!upd.hasUpdate
            compositor.updateLatestVersion = String(upd.latestVersion || "")
            compositor.updateChannel = String(upd.channel || "stable")
        }
        var lp = snap.longpress
        if (lp && lp.ok && lp.seq && lp.seq > compositor.lastLongPressSeq) {
            compositor.lastLongPressSeq = lp.seq
            if (lp.url && !compositor.addressSheetOpen && !compositor.bookmarksSheetOpen && !compositor.pinModalOpen) {
                compositor.openPageActionMenu(String(lp.url), String(lp.title || ""), "")
            }
        }
        var im = snap.im
        if (im && im.ok) {
            compositor.nativeImAvailable = !!im.available
            compositor.nativeImVisible = !!im.visible
            compositor.nativeImHeight = Number(im.height || 0)
            if (im.events && im.events.length > 0) {
                for (var ei = 0; ei < im.events.length; ei++) {
                    var ev = im.events[ei]
                    if (ev && ev.seq && ev.seq > compositor.lastImEventSeq) {
                        compositor.lastImEventSeq = ev.seq
                        compositor.applyNativeImEvent(ev)
                    }
                }
            }
        }
    }

    function startUiEventLongPoll() {
        if (bridgePort <= 0) return
        var xhr = new XMLHttpRequest()
        xhr.open("GET", "http://127.0.0.1:" + bridgePort + "/ui/events?since=" + compositor.lastUiVer, true)
        if (bridgeToken && bridgeToken.length > 0) {
            xhr.setRequestHeader("X-TechWeb-Token", bridgeToken)
        }
        xhr.onreadystatechange = function() {
            if (xhr.readyState === XMLHttpRequest.DONE) {
                if (xhr.status === 200) {
                    try {
                        compositor.applySnapshot(JSON.parse(xhr.responseText || "{}"))
                    } catch (e) {}
                    uiRetryTimer.interval = 30
                } else {
                    uiRetryTimer.interval = 700
                }
                uiRetryTimer.restart()
            }
        }
        xhr.send(null)
    }

    function pollState() {
        bridgeRequest("GET", "/state", null, function(st) {
            if (st && st.ok) {
                if (st.url) compositor.currentUrl = st.url
                if (st.title) compositor.currentTitle = st.title
                compositor.canGoBack = !!st.canGoBack
                compositor.canGoForward = !!st.canGoForward
                if (st.tabs) compositor.openTabs = st.tabs
            }
        })
    }

    function applyBookmarksData(res) {
        if (!res || !res.ok) return
        compositor.bookmarksReadOnly = !!res.readOnly
        if (res.bookmarks) compositor.savedBookmarks = res.bookmarks
        compositor.bookmarkFolders = res.folders || []
        compositor.rootBookmarks = res.rootBookmarks || res.bookmarks || []
        compositor.folderBookmarks = res.folderBookmarks || ({})
        if (compositor.activeBookmarkFolder.length > 0 && !compositor.folderBookmarks[compositor.activeBookmarkFolder]) {
            compositor.activeBookmarkFolder = ""
        }
    }

    function loadBookmarks() {
        bridgeRequest("GET", "/bookmarks", null, function(res) {
            compositor.applyBookmarksData(res)
        })
    }

    function showNativeIm(target, mode, text) {
        bridgeRequest("POST", "/im/show", {
            "target": target || "qml",
            "mode": mode || "text",
            "text": String(text || "")
        }, function(res) {
            if (res && res.available !== undefined) {
                compositor.nativeImAvailable = !!res.available
            }
        })
    }

    function hideNativeIm() {
        bridgeRequest("POST", "/im/hide", {}, null)
    }

    function syncNativeKeyboard() {
        if (bookmarksSheetOpen && bmInputTarget.length > 0) {
            var mode = (bmInputTarget === "pageUrl") ? "url" : "text"
            var curTxt = (bmInputTarget === "folderName") ? bmFolderNameInput
                       : (bmInputTarget === "pageTitle" ? bmPageTitleInput : bmPageUrlInput)
            showNativeIm("qml", mode, curTxt)
        } else if (addressSheetOpen) {
            showNativeIm("qml", "url", urlInput.text)
        } else if (webInputOpen) {
            showNativeIm("web", activeFieldIsPassword ? "password" : "web", "")
        } else {
            hideNativeIm()
        }
    }

    function applyNativeImEvent(ev) {
        if (!ev || !ev.op) return
        if (ev.op === "hide") {
            if (webInputOpen) {
                webInputOpen = false
                lastWebInputFocused = false
                bridgeRequest("POST", "/blur", {}, null)
            }
            if (bookmarksSheetOpen && bmInputTarget.length > 0) {
                bmInputTarget = ""
            }
            return
        }
        if (ev.op === "text") {
            var bs = Number(ev.backspaces || 0)
            var ins = String(ev.text || "")
            if (bookmarksSheetOpen && bmInputTarget.length > 0) {
                if (bmInputTarget === "folderName") {
                    if (bs > 0) bmFolderNameInput = bmFolderNameInput.slice(0, Math.max(0, bmFolderNameInput.length - bs))
                    if (ins.length > 0) bmFolderNameInput = bmFolderNameInput + ins
                } else if (bmInputTarget === "pageTitle") {
                    if (bs > 0) bmPageTitleInput = bmPageTitleInput.slice(0, Math.max(0, bmPageTitleInput.length - bs))
                    if (ins.length > 0) bmPageTitleInput = bmPageTitleInput + ins
                } else if (bmInputTarget === "pageUrl") {
                    if (bs > 0) bmPageUrlInput = bmPageUrlInput.slice(0, Math.max(0, bmPageUrlInput.length - bs))
                    if (ins.length > 0) bmPageUrlInput = bmPageUrlInput + ins
                }
            } else if (addressSheetOpen) {
                var cur = urlInput.text
                if (urlReplaceOnNextType) {
                    cur = ""
                    urlReplaceOnNextType = false
                }
                if (bs > 0) cur = cur.slice(0, Math.max(0, cur.length - bs))
                if (ins.length > 0) cur = cur + ins
                urlInput.text = cur
                urlInput.cursorPosition = urlInput.text.length
            }
        } else if (ev.op === "key") {
            var k = String(ev.key || "")
            if (k === "Backspace") {
                if (bookmarksSheetOpen && bmInputTarget.length > 0) {
                    if (bmInputTarget === "folderName" && bmFolderNameInput.length > 0) bmFolderNameInput = bmFolderNameInput.slice(0, -1)
                    else if (bmInputTarget === "pageTitle" && bmPageTitleInput.length > 0) bmPageTitleInput = bmPageTitleInput.slice(0, -1)
                    else if (bmInputTarget === "pageUrl" && bmPageUrlInput.length > 0) bmPageUrlInput = bmPageUrlInput.slice(0, -1)
                } else if (addressSheetOpen) {
                    if (urlReplaceOnNextType) {
                        urlInput.text = ""
                        urlReplaceOnNextType = false
                    } else if (urlInput.text.length > 0) {
                        urlInput.text = urlInput.text.slice(0, -1)
                    }
                }
            } else if (k === "Enter") {
                if (bookmarksSheetOpen && bmInputTarget.length > 0) {
                    if (bmFormMode === "add_page" && bmInputTarget === "pageTitle" && bmPageUrlInput.trim().length === 0) {
                        bmInputTarget = "pageUrl"
                    } else {
                        submitBookmarkForm()
                    }
                } else if (addressSheetOpen) {
                    navigateTo(urlInput.text)
                }
            }
        }
    }

    // === Bookmarks Manager, Page Actions & Navigation Helpers ===
    // Implements clipboard copy, long-press action menu, bookmark/folder CRUD, and URL navigation.
    function showQuickToast(msg) {
        compositor.quickToastText = String(msg || "")
        quickToastTimer.restart()
    }

    function copyTextToClipboard(txt) {
        var s = String(txt || "").trim()
        if (!s) return
        clipboardHelper.text = s
        clipboardHelper.selectAll()
        clipboardHelper.copy()
        showQuickToast(compositor.t("📋 Skopiowano adres", "📋 Link copied", "📋 Link kopiert", "📋 Lien copié", "📋 Enlace copiado"))
    }

    function openPageActionMenu(url, title, bmId) {
        var u = String(url || "").trim()
        if (!u) return
        drawerOpen = false
        quickMenuOpen = false
        historySheetOpen = false
        importExportSheetOpen = false
        addressSheetOpen = false
        webInputOpen = false
        pinModalOpen = false
        bookmarksSheetOpen = false
        bmFormMode = ""
        bmInputTarget = ""
        pageActionUrl = u
        pageActionTitle = String(title || "").trim() || displayHost(u)
        pageActionBookmarkId = String(bmId || "")
        pageActionOpen = true
    }

    function openBookmarkDestinationPicker(url, title) {
        var u = String(url || "").trim()
        if (!u) return
        pageActionOpen = false
        drawerOpen = false
        quickMenuOpen = false
        historySheetOpen = false
        importExportSheetOpen = false
        addressSheetOpen = false
        webInputOpen = false
        pinModalOpen = false
        activeBookmarkFolder = ""
        bmPageUrlInput = u
        bmPageTitleInput = String(title || "").trim() || displayHost(u)
        bmPageFolderChoice = ""
        bmMoveTarget = null
        bmPendingSaveAfterNewFolder = false
        bmInputTarget = ""
        bmStatusToast = ""
        bmFormMode = "save_target"
        bookmarksSheetOpen = true
        loadBookmarks()
    }

    function savePendingBookmarkToFolder(folderName) {
        var u = String(bmPageUrlInput || "").trim()
        if (!u) return
        var ttl = String(bmPageTitleInput || "").trim() || displayHost(u)
        var fld = String(folderName || "")
        bridgeRequest("POST", "/bookmarks/add", {
            "title": ttl,
            "url": u,
            "folder": fld
        }, function(res) {
            if (res && res.ok) {
                compositor.applyBookmarksData(res)
                compositor.bmFormMode = ""
                compositor.bmInputTarget = ""
                compositor.bmPendingSaveAfterNewFolder = false
                compositor.activeBookmarkFolder = fld
                compositor.bmStatusToast = fld.length > 0
                    ? compositor.t("Dodano do folderu: " + fld, "Added to folder: " + fld)
                    : compositor.t("Dodano jako osobną stronę", "Added as standalone page")
            }
        })
    }

    function openBookmarksManager() {
        drawerOpen = false
        quickMenuOpen = false
        historySheetOpen = false
        importExportSheetOpen = false
        addressSheetOpen = false
        webInputOpen = false
        pinModalOpen = false
        pageActionOpen = false
        activeBookmarkFolder = ""
        bmFormMode = ""
        bmInputTarget = ""
        bmMoveTarget = null
        bmPendingSaveAfterNewFolder = false
        bmStatusToast = ""
        bookmarksSheetOpen = true
        loadBookmarks()
    }

    function toggleQuickMenu() {
        var next = !quickMenuOpen
        closeAllOverlays()
        quickMenuOpen = next
    }

    function formatHistoryTime(unixSec) {
        var ts = Number(unixSec || 0)
        if (ts <= 0) return ""
        var d = new Date(ts * 1000)
        var hh = ("0" + d.getHours()).slice(-2)
        var mm = ("0" + d.getMinutes()).slice(-2)
        var dd = ("0" + d.getDate()).slice(-2)
        var mo = ("0" + (d.getMonth() + 1)).slice(-2)
        var now = new Date()
        if (d.getFullYear() === now.getFullYear() && d.getMonth() === now.getMonth() && d.getDate() === now.getDate()) {
            return hh + ":" + mm
        }
        return dd + "." + mo + " " + hh + ":" + mm
    }

    function openHistorySheet() {
        closeAllOverlays()
        historySheetOpen = true
        bridgeRequest("GET", "/history", null, function(res) {
            if (res && res.ok) {
                compositor.historyReadOnly = !!res.readOnly
                compositor.historyItems = res.items || []
            }
        })
    }

    function clearBrowsingHistory() {
        if (isChildProfile || historyReadOnly) return
        bridgeRequest("POST", "/history/clear", {}, function(res) {
            if (res && res.ok) {
                compositor.historyItems = []
                compositor.showQuickToast(compositor.t("Wyczyszczono historię", "History cleared", "Verlauf gelöscht", "Historique effacé", "Historial borrado"))
            }
        })
    }

    function openPasswordsVault() {
        closeAllOverlays()
        if (isChildProfile) {
            showQuickToast(compositor.t("Dostępne tylko w profilu Dorosły", "Adult profile only", "Nur im Erwachsenenprofil", "Profil Adulte uniquement", "Solo en perfil Adulto"))
            return
        }
        bridgeRequest("POST", "/open-settings", { "page": "vault" }, function(res) {
            if (res && res.ok) {
                compositor.showQuickToast(compositor.t("Otwieranie sejfu haseł...", "Opening Password Vault...", "Passwort-Tresor wird geöffnet...", "Ouverture du coffre...", "Abriendo bóveda..."))
            }
        })
    }

    function loadImportCandidates() {
        bridgeRequest("GET", "/data/import-candidates", null, function(res) {
            if (res && res.ok) {
                compositor.importCandidates = res.files || []
            }
        })
    }

    function openImportExportSheet() {
        closeAllOverlays()
        if (isChildProfile) {
            showQuickToast(compositor.t("Dostępne tylko w profilu Dorosły", "Adult profile only", "Nur im Erwachsenenprofil", "Profil Adulte uniquement", "Solo en perfil Adulto"))
            return
        }
        importExportToast = ""
        importExportBusy = false
        importExportSheetOpen = true
        loadImportCandidates()
    }

    function exportBookmarksHtml() {
        if (importExportBusy) return
        importExportBusy = true
        bridgeRequest("POST", "/data/export-bookmarks", {}, function(res) {
            compositor.importExportBusy = false
            if (res && res.ok) {
                var fname = res.filename || "tech-web-bookmarks.html"
                compositor.importExportToast = compositor.t(
                    "Wyeksportowano " + (res.count || 0) + " zakładek → Downloads/" + fname,
                    "Exported " + (res.count || 0) + " bookmarks → Downloads/" + fname
                )
                compositor.loadImportCandidates()
            } else {
                compositor.importExportToast = compositor.t("Błąd eksportu zakładek", "Bookmark export failed")
            }
        })
    }

    function importBookmarksFile(filePath) {
        if (importExportBusy || !filePath) return
        importExportBusy = true
        bridgeRequest("POST", "/data/import-bookmarks", { "path": filePath }, function(res) {
            compositor.importExportBusy = false
            if (res && res.ok) {
                compositor.applyBookmarksData(res)
                compositor.importExportToast = compositor.t(
                    "Zaimportowano " + (res.imported || 0) + " nowych zakładek (" + (res.filename || "") + ")",
                    "Imported " + (res.imported || 0) + " new bookmarks (" + (res.filename || "") + ")"
                )
            } else {
                compositor.importExportToast = compositor.t("Błąd importu: ", "Import error: ") + ((res && res.error) ? res.error : "unknown")
            }
        })
    }

    function openNewFolderForm() {
        bmFormMode = "new_folder"
        bmFolderNameInput = ""
        bmInputTarget = "folderName"
        bmPendingSaveAfterNewFolder = false
        bmStatusToast = ""
    }

    function openAddPageForm() {
        bmFormMode = "add_page"
        bmPageTitleInput = ""
        bmPageUrlInput = ""
        bmPageFolderChoice = activeBookmarkFolder
        bmInputTarget = "pageTitle"
        bmStatusToast = ""
    }

    function bookmarkCurrentPage() {
        var u = (currentUrl || "").trim()
        if (!u) return
        var ttl = (currentTitle || "").trim() || displayHost(u)
        var targetFolder = activeBookmarkFolder
        bridgeRequest("POST", "/bookmarks/add", {
            "title": ttl,
            "url": u,
            "folder": targetFolder
        }, function(res) {
            if (res && res.ok) {
                compositor.applyBookmarksData(res)
                compositor.bmStatusToast = targetFolder.length > 0
                    ? compositor.t("Dodano do folderu: " + targetFolder, "Added to folder: " + targetFolder)
                    : compositor.t("Dodano stronę do zakładek", "Added page to bookmarks")
            }
        })
    }

    function submitBookmarkForm() {
        if (bmFormMode === "new_folder") {
            var fn = bmFolderNameInput.trim()
            if (!fn) return
            var shouldSaveTarget = bmPendingSaveAfterNewFolder
            bridgeRequest("POST", "/bookmarks/folder/create", { "name": fn }, function(res) {
                if (res && res.ok) {
                    compositor.applyBookmarksData(res)
                    compositor.bmFolderNameInput = ""
                    if (shouldSaveTarget && compositor.bmPageUrlInput.trim().length > 0) {
                        compositor.savePendingBookmarkToFolder(fn)
                    } else {
                        compositor.bmFormMode = ""
                        compositor.bmInputTarget = ""
                        compositor.bmPendingSaveAfterNewFolder = false
                        compositor.bmStatusToast = compositor.t("Utworzono folder: " + fn, "Created folder: " + fn)
                    }
                }
            })
        } else if (bmFormMode === "add_page") {
            var u = bmPageUrlInput.trim()
            if (!u) return
            var ttl = bmPageTitleInput.trim() || displayHost(u) || u
            var fld = bmPageFolderChoice
            bridgeRequest("POST", "/bookmarks/add", {
                "title": ttl,
                "url": u,
                "folder": fld
            }, function(res) {
                if (res && res.ok) {
                    compositor.applyBookmarksData(res)
                    compositor.bmFormMode = ""
                    compositor.bmInputTarget = ""
                    compositor.bmPageTitleInput = ""
                    compositor.bmPageUrlInput = ""
                    compositor.bmStatusToast = compositor.t("Zapisano stronę", "Page saved")
                }
            })
        }
    }

    function deleteBookmarkById(bmId) {
        if (!bmId) return
        bridgeRequest("POST", "/bookmarks/delete", { "id": bmId }, function(res) {
            if (res && res.ok) {
                compositor.applyBookmarksData(res)
            }
        })
    }

    function deleteFolderByName(folderName) {
        if (!folderName) return
        bridgeRequest("POST", "/bookmarks/folder/delete", { "name": folderName }, function(res) {
            if (res && res.ok) {
                compositor.activeBookmarkFolder = ""
                compositor.applyBookmarksData(res)
                compositor.bmStatusToast = compositor.t("Usunięto folder (strony przeniesiono do głównych)", "Folder deleted (pages moved to root)")
            }
        })
    }

    function moveBookmarkToFolder(bmId, targetFolder) {
        if (!bmId) return
        bridgeRequest("POST", "/bookmarks/move", { "id": bmId, "folder": targetFolder || "" }, function(res) {
            if (res && res.ok) {
                compositor.bmFormMode = ""
                compositor.bmMoveTarget = null
                compositor.applyBookmarksData(res)
                compositor.bmStatusToast = targetFolder
                    ? compositor.t("Przeniesiono do: " + targetFolder, "Moved to: " + targetFolder)
                    : compositor.t("Przeniesiono na listę główną", "Moved to main list")
            }
        })
    }

    function navigateTo(rawUrl) {
        var cleaned = (rawUrl || "").trim()
        if (!cleaned) return
        addressSheetOpen = false
        drawerOpen = false
        quickMenuOpen = false
        historySheetOpen = false
        importExportSheetOpen = false
        webInputOpen = false
        bookmarksSheetOpen = false
        pageActionOpen = false
        bmFormMode = ""
        bmInputTarget = ""
        bmMoveTarget = null
        bmPendingSaveAfterNewFolder = false
        bridgeRequest("POST", "/navigate", { "url": cleaned }, null)
    }

    function closeAllOverlays() {
        var wasWebInput = webInputOpen
        addressSheetOpen = false
        webInputOpen = false
        drawerOpen = false
        quickMenuOpen = false
        historySheetOpen = false
        importExportSheetOpen = false
        bookmarksSheetOpen = false
        pageActionOpen = false
        bmFormMode = ""
        bmInputTarget = ""
        bmMoveTarget = null
        bmPendingSaveAfterNewFolder = false
        pinModalOpen = false
        pinDigits = ""
        pinErrorMsg = ""
        if (wasWebInput) {
            lastWebInputFocused = false
            bridgeRequest("POST", "/blur", {}, null)
        }
    }

    // === Guardian PIN Flow, OTP/Calendar Actions & Surface Sizing ===
    // Handles Child->Adult PIN verification, OTP autofill, Tech-Calendar handoff, and scaled fullscreen sizing.
    function openGuardianPinModal() {
        drawerOpen = false
        quickMenuOpen = false
        historySheetOpen = false
        importExportSheetOpen = false
        addressSheetOpen = false
        webInputOpen = false
        pinDigits = ""
        pinErrorMsg = ""
        pinModalOpen = true
        bridgeRequest("GET", "/parental/status", null, function(st) {
            if (st && st.ok) {
                compositor.pinLockoutSec = Number(st.lockedRemainingSec || 0)
            }
        })
    }

    function appendPinDigit(d) {
        if (pinBusy || pinLockoutSec > 0 || pinDigits.length >= 6) return
        pinErrorMsg = ""
        pinDigits = pinDigits + String(d)
        if (pinDigits.length === 6) {
            submitGuardianPin()
        }
    }

    function submitGuardianPin() {
        if (pinBusy || pinDigits.length !== 6) return
        pinBusy = true
        var entered = pinDigits
        bridgeRequest("POST", "/parental/switch", {
            "target": "adult",
            "pin": entered,
            "context": "compositor_switch_to_adult",
            "relaunch": true
        }, function(res) {
            compositor.pinBusy = false
            compositor.pinDigits = ""
            if (res && res.ok) {
                compositor.pinModalOpen = false
                compositor.bridgeRequest("POST", "/power/wake", {}, null)
                Qt.quit()
            } else {
                var rem = Number((res && res.lockedRemainingSec) || 0)
                compositor.pinLockoutSec = rem
                if (rem > 0) {
                    compositor.pinErrorMsg = compositor.t(
                        "Blokada na " + rem + " s (zapisano w logach)",
                        "Locked for " + rem + "s (logged)",
                        "Gesperrt für " + rem + " s (protokolliert)",
                        "Verrouillé pendant " + rem + " s (enregistré)",
                        "Bloqueado " + rem + " s (registrado)"
                    )
                } else {
                    compositor.pinErrorMsg = compositor.t(
                        "Nieprawidłowy 6-cyfrowy PIN (zapisano próbę)",
                        "Wrong 6-digit PIN (attempt logged)",
                        "Falsche 6-stellige PIN (Versuch protokolliert)",
                        "Code PIN incorrect (tentative enregistrée)",
                        "PIN de 6 dígitos incorrecto (intento registrado)"
                    )
                }
            }
        })
    }

    function submitWebInput() {
        addressSheetOpen = false
        webInputOpen = false
        drawerOpen = false
        lastWebInputFocused = false
        // Send Enter with atomic deferred blur inside content.js so /blur can never
        // race ahead of Enter or tear down Google's mobile search overlay before submit.
        bridgeRequest("POST", "/key", { "key": "Enter", "blurAfter": true }, null)
    }

    function consumePendingOtp() {
        if (!pendingOtpCode) return
        pendingOtpCode = ""
        pendingOtpSender = ""
        bridgeRequest("POST", "/otp/consume", {}, null)
    }

    function dismissPendingOtp() {
        pendingOtpCode = ""
        pendingOtpSender = ""
        bridgeRequest("POST", "/otp/dismiss", {}, null)
    }

    function sendDetectedCalendarEvent() {
        if (!pendingCalTitle) return
        pendingCalTitle = ""
        pendingCalSub = ""
        bridgeRequest("POST", "/calendar/send-detected", {}, null)
    }

    function dismissPendingCalendar() {
        pendingCalTitle = ""
        pendingCalSub = ""
        bridgeRequest("POST", "/calendar/dismiss", {}, null)
    }

    function sendCurrentPageToCalendar() {
        drawerOpen = false
        bridgeRequest("POST", "/calendar/send-page", {}, null)
    }

    function openUpdatesPage() {
        drawerOpen = false
        updateBannerDismissed = true
        bridgeRequest("POST", "/open-updates", {}, null)
    }

    function setViewportMode(targetMode) {
        var next = (targetMode === "desktop") ? "desktop" : "mobile"
        compositor.viewportMode = next
        compositor.drawerOpen = false
        bridgeRequest("POST", "/viewport-mode", { "mode": next, "reload": true }, null)
        showQuickToast(next === "mobile"
            ? compositor.t("📱 Tryb mobilny (385px)", "📱 Mobile mode (385px)")
            : compositor.t("🖥 Tryb komputerowy", "🖥 Desktop mode"))
    }

    function setUpdateChannel(ch) {
        var target = (ch === "alpha") ? "alpha" : "stable"
        compositor.updateChannel = target
        compositor.updateAvailable = false
        compositor.updateLatestVersion = ""
        compositor.updateBannerDismissed = false
        bridgeRequest("POST", "/update/channel", { channel: target }, null)
    }

    function syncToplevelSize() {
        if (!activeToplevel || !activeShellItem || !activeShellItem.surface) return
        var s = Math.max(1, compositor.uiScale)
        var r = Math.max(1, compositor.renderScale)
        var baseW = Math.max(320, Math.round(hostWin.width / s))
        var maxW = Math.max(baseW, Math.round(hostWin.width / r))
        // Chromium --kiosk enforces a 500 DIP minimum width on TYPE_NORMAL windows.
        // Request a deterministic, strictly bounded width (500..maxW) and proportional
        // height so rendered pixels stay 1:1 square with zero feedback resize loops.
        var w = Math.min(maxW, Math.max(500, baseW))
        var h = Math.max(240, Math.round(hostWin.viewportHeight * (w / Math.max(1, hostWin.width))))
        // Fullscreen paired with Chromium --kiosk keeps single-tab and multi-tab views
        // completely free of desktop tab strip, URL/bookmarks bars, min/max/close buttons,
        // and Chromium's "Press Esc to exit full screen" bubble.
        try {
            activeToplevel.sendFullscreen(Qt.size(w, h))
        } catch (e) {
            // Toplevel may already be tearing down during tab/window close
        }
    }

    Component.onDestruction: {
        bridgeRequest("POST", "/power/wake", {}, null)
    }

    Timer {
        id: raiseShowTimer
        interval: 80
        repeat: false
        onTriggered: {
            hostWin.visible = true
            compositor.syncToplevelSize()
        }
    }

    Timer {
        id: pinLockoutTimer
        interval: 1000
        repeat: true
        running: compositor.pinLockoutSec > 0
        onTriggered: {
            if (compositor.pinLockoutSec > 0) compositor.pinLockoutSec -= 1
        }
    }

    Timer {
        id: uiRetryTimer
        interval: 400
        repeat: false
        running: true
        onTriggered: compositor.startUiEventLongPoll()
    }

    Timer {
        id: initBookmarksTimer
        interval: 1200
        repeat: false
        running: true
        onTriggered: compositor.loadBookmarks()
    }

    // === Wayland Output & Browser Host Window ===
    // Hosts the scaled Chromium viewport, interactive overlays, gesture bottom bar, and fallback keyboard.
    WaylandOutput {
        id: output
        compositor: compositor
        sizeFollowsWindow: true
        scaleFactor: compositor.renderScale

        window: Window {
            id: hostWin
            width: Screen.width > 0 ? Screen.width : 1080
            height: Screen.height > 0 ? Screen.height : 2340
            visible: true
            color: "#090f1c"
            title: compositor.initialTitle

            onClosing: {
                close.accepted = true
                compositor.bridgeRequest("POST", "/power/wake", {}, null)
                if (compositor.activeToplevel) {
                    try { compositor.activeToplevel.sendClose() } catch (e) {}
                }
                Qt.quit()
            }

            readonly property int s: Math.max(1, compositor.uiScale)
            readonly property int navBarHeight: compositor.isWebApp
                ? (compositor.webAppBarCollapsed ? 0 : Math.round(42 * s))
                : Math.round(56 * s)
            readonly property int inputDockHeight: compositor.addressSheetOpen
                ? Math.round(62 * s)
                : (compositor.webInputOpen ? Math.round(44 * s) : 0)
            readonly property int keyboardHeight: (compositor.addressSheetOpen || compositor.webInputOpen) ? Math.round(236 * s) : 0
            readonly property int viewportHeight: Math.max(
                Math.round(240 * s),
                height - navBarHeight - (compositor.webInputOpen ? (inputDockHeight + keyboardHeight) : 0)
            )

            readonly property real baseLogicalW: Math.min(
                Math.max(320, hostWin.width / Math.max(1, compositor.renderScale)),
                Math.max(500, hostWin.width / hostWin.s)
            )
            readonly property real baseLogicalH: Math.max(
                240,
                hostWin.viewportHeight * (baseLogicalW / Math.max(1, hostWin.width))
            )
            readonly property real activeSurfW: (compositor.activeShellItem && compositor.activeShellItem.surfW >= 320 && compositor.activeShellItem.surfW <= hostWin.width)
                ? compositor.activeShellItem.surfW : baseLogicalW
            readonly property real activeSurfH: (compositor.activeShellItem && compositor.activeShellItem.surfH >= 240 && compositor.activeShellItem.surfH <= hostWin.height)
                ? compositor.activeShellItem.surfH : baseLogicalH

            onViewportHeightChanged: resizeDebounce.restart()
            onWidthChanged: resizeDebounce.restart()

            Timer {
                id: resizeDebounce
                interval: 80
                repeat: false
                onTriggered: compositor.syncToplevelSize()
            }

            // === Web Viewport, Popup Layer & Startup Splash ===
            // Scales Chromium's logical Wayland surface 1:1 to hostWin and displays a splash until first paint.
            // 1. Web content viewport — sized to the Wayland surface's exact logical DIPs and
            // scaled via QQuickItem transform so Qt Quick maps raw wl_touch coordinates 1:1 even
            // when Chromium clamps window width (e.g. 500 DIPs in --kiosk) or during resizes.
            Item {
                id: viewportClip
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                height: hostWin.viewportHeight
                clip: true

                Item {
                    id: surfaceContainer
                    width: hostWin.activeSurfW
                    height: hostWin.activeSurfH
                    transform: Scale {
                        origin.x: 0
                        origin.y: 0
                        xScale: hostWin.width / Math.max(1, surfaceContainer.width)
                        yScale: hostWin.viewportHeight / Math.max(1, surfaceContainer.height)
                    }
                }

                Item {
                    id: popupContainer
                    width: surfaceContainer.width
                    height: surfaceContainer.height
                    transform: Scale {
                        origin.x: 0
                        origin.y: 0
                        xScale: hostWin.width / Math.max(1, popupContainer.width)
                        yScale: hostWin.viewportHeight / Math.max(1, popupContainer.height)
                    }
                    z: 10
                }

                // Startup splash before Chromium commits its first frame
                Rectangle {
                    id: splashOverlay
                    anchors.fill: parent
                    color: "#090f1c"
                    visible: surfaceContainer.children.length === 0

                    Column {
                        anchors.centerIn: parent
                        spacing: 14 * hostWin.s

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "</>"
                            color: "#00e5ff"
                            font.pixelSize: 48 * hostWin.s
                            font.bold: true
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: compositor.initialTitle
                            color: "#e6f1ff"
                            font.pixelSize: 22 * hostWin.s
                            font.bold: true
                        }

                        Text {
                            anchors.horizontalCenter: parent.horizontalCenter
                            text: "Starting Tech-Web engine..."
                            color: "#8ba3c7"
                            font.pixelSize: 14 * hostWin.s
                        }
                    }
                }
            }

            // Effective keyboard height: native Sailfish OS Maliit area when available, else fallback QML keyboard
            readonly property real activeKeyboardHeight: (compositor.addressSheetOpen || compositor.webInputOpen || (compositor.bookmarksSheetOpen && compositor.bmInputTarget.length > 0))
                ? (compositor.nativeImAvailable
                    ? (compositor.nativeImHeight > 0
                        ? compositor.nativeImHeight
                        : (compositor.nativeImVisible ? Math.round(hostWin.height * 0.34) : Math.round(hostWin.height * 0.33)))
                    : touchKeyboardLoader.height)
                : 0

            // Hidden clipboard helper (native Qt5 Wayland clipboard write without external binaries)
            TextEdit {
                id: clipboardHelper
                visible: false
                width: 0
                height: 0
            }

            Timer {
                id: quickToastTimer
                interval: 2200
                repeat: false
                onTriggered: compositor.quickToastText = ""
            }

            // === Overlay Scrim & Guardian PIN Keypad Modal ===
            // Dims background content behind open sheets and renders the 6-digit PIN modal for Child->Adult switching.
            // 2. Dim scrim when drawer, quick menu, history, import/export, bookmarks, page actions, address sheet or Guardian PIN modal is open
            Rectangle {
                anchors.fill: parent
                z: 40
                color: (compositor.quickMenuOpen && !compositor.addressSheetOpen && !compositor.drawerOpen && !compositor.pinModalOpen && !compositor.bookmarksSheetOpen && !compositor.pageActionOpen && !compositor.historySheetOpen && !compositor.importExportSheetOpen)
                       ? "#24050912"
                       : "#99050912"
                visible: compositor.addressSheetOpen || compositor.drawerOpen || compositor.pinModalOpen || compositor.bookmarksSheetOpen || compositor.pageActionOpen || compositor.quickMenuOpen || compositor.historySheetOpen || compositor.importExportSheetOpen
                MouseArea {
                    anchors.fill: parent
                    onClicked: compositor.closeAllOverlays()
                }
            }

            // 2b. Built-in 6-Digit Guardian PIN Keypad Modal (for Child -> Adult switch)
            Rectangle {
                id: guardianPinModal
                z: 95
                visible: compositor.pinModalOpen
                anchors.centerIn: parent
                width: Math.min(parent.width - 28 * hostWin.s, 330 * hostWin.s)
                height: pinModalCol.implicitHeight + 32 * hostWin.s
                radius: 18 * hostWin.s
                color: "#0e1a2f"
                border.color: "#2ee59d"
                border.width: Math.max(2, Math.round(hostWin.s * 0.6))

                Column {
                    id: pinModalCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        margins: 16 * hostWin.s
                    }
                    spacing: 12 * hostWin.s

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: compositor.t(
                            "🔒 PIN Opiekuna (6 cyfr)",
                            "🔒 Guardian PIN (6 digits)",
                            "🔒 Eltern-PIN (6 Ziffern)",
                            "🔒 Code PIN parental (6 chiffres)",
                            "🔒 PIN de tutor (6 dígitos)"
                        )
                        color: "#2ee59d"
                        font.pixelSize: 16 * hostWin.s
                        font.bold: true
                    }

                    Text {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: compositor.pinLockoutSec > 0
                              ? compositor.t(
                                  "Blokada czasowa: " + compositor.pinLockoutSec + " s",
                                  "Locked out: " + compositor.pinLockoutSec + "s",
                                  "Zeitsperre: " + compositor.pinLockoutSec + " s",
                                  "Verrouillage : " + compositor.pinLockoutSec + " s",
                                  "Bloqueo temporal: " + compositor.pinLockoutSec + " s"
                                )
                              : compositor.t(
                                  "Wpisz PIN, aby przełączyć na profil Dorosły",
                                  "Enter PIN to switch to Adult profile",
                                  "PIN eingeben für Erwachsenenprofil",
                                  "Entrez le PIN pour passer en profil Adulte",
                                  "Introduce el PIN para pasar al perfil Adulto"
                                )
                        color: compositor.pinLockoutSec > 0 ? "#ff6b81" : "#9db8de"
                        font.pixelSize: 12 * hostWin.s
                        wrapMode: Text.Wrap
                    }

                    // 6 PIN dot indicators
                    Row {
                        anchors.horizontalCenter: parent.horizontalCenter
                        spacing: 10 * hostWin.s
                        Repeater {
                            model: 6
                            delegate: Rectangle {
                                width: 14 * hostWin.s
                                height: 14 * hostWin.s
                                radius: 7 * hostWin.s
                                color: index < compositor.pinDigits.length ? "#2ee59d" : "#1c2e4d"
                                border.color: "#38527a"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.4))
                            }
                        }
                    }

                    Text {
                        visible: compositor.pinErrorMsg.length > 0
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: compositor.pinErrorMsg
                        color: "#ff6b81"
                        font.pixelSize: 12 * hostWin.s
                        wrapMode: Text.Wrap
                    }

                    // Numeric keypad 1..9, Cancel, 0, Backspace
                    Grid {
                        anchors.horizontalCenter: parent.horizontalCenter
                        columns: 3
                        spacing: 8 * hostWin.s

                        Repeater {
                            model: ["1","2","3","4","5","6","7","8","9","✕","0","⌫"]
                            delegate: Rectangle {
                                width: 78 * hostWin.s
                                height: 48 * hostWin.s
                                radius: 12 * hostWin.s
                                color: pkMa.pressed
                                       ? "#2ee59d"
                                       : (modelData === "✕" ? "#2b1925" : "#172742")

                                Text {
                                    anchors.centerIn: parent
                                    text: modelData
                                    color: pkMa.pressed
                                           ? "#06111f"
                                           : (modelData === "✕" ? "#ff6b81" : "#eef5ff")
                                    font.pixelSize: 18 * hostWin.s
                                    font.bold: true
                                }

                                MouseArea {
                                    id: pkMa
                                    anchors.fill: parent
                                    onClicked: {
                                        if (modelData === "✕") {
                                            compositor.pinModalOpen = false
                                            compositor.pinDigits = ""
                                            compositor.pinErrorMsg = ""
                                        } else if (modelData === "⌫") {
                                            if (compositor.pinDigits.length > 0) {
                                                compositor.pinDigits = compositor.pinDigits.slice(0, -1)
                                            }
                                        } else {
                                            compositor.appendPinDigit(modelData)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // === Thumb-First Bottom Action Drawer ===
            // Displays open tabs, quick actions (viewport toggle, bookmarks, settings, profile switch), and updates.
            // 3. Thumb-First Bottom Action Drawer (Tabs, Bookmarks, Quick Actions)
            Rectangle {
                id: actionDrawer
                z: 50
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: bottomNavBar.top
                height: Math.min(hostWin.height * 0.62, drawerCol.implicitHeight + 28 * hostWin.s)
                color: "#0f192d"
                visible: compositor.drawerOpen
                radius: 18 * hostWin.s

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 18 * hostWin.s
                    color: parent.color
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#223656"
                }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 14 * hostWin.s
                    contentHeight: drawerCol.implicitHeight
                    clip: true

                    Column {
                        id: drawerCol
                        width: parent.width
                        spacing: 12 * hostWin.s

                        // Drag handle visual
                        Rectangle {
                            anchors.horizontalCenter: parent.horizontalCenter
                            width: 44 * hostWin.s
                            height: 4 * hostWin.s
                            radius: 2 * hostWin.s
                            color: "#38527a"
                        }

                        // Quick actions row (New Tab / Reload / Settings / Close App)
                        Row {
                            width: parent.width
                            spacing: 6 * hostWin.s

                            Rectangle {
                                width: (parent.width - 18 * hostWin.s) / 4
                                height: 46 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("+ Karta", "+ Tab", "+ Tab", "+ Onglet", "+ Pestaña")
                                    color: "#00e5ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.drawerOpen = false
                                        compositor.bridgeRequest("POST", "/newtab", {}, function() {
                                            compositor.pollState()
                                            compositor.addressSheetOpen = true
                                            urlInput.text = ""
                                            urlInput.forceActiveFocus()
                                        })
                                    }
                                }
                            }

                            Rectangle {
                                width: (parent.width - 18 * hostWin.s) / 4
                                height: 46 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("↻ Odśwież", "↻ Reload", "↻ Neu laden", "↻ Recharger", "↻ Recargar")
                                    color: "#e6f1ff"
                                    font.pixelSize: 12 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.drawerOpen = false
                                        compositor.bridgeRequest("POST", "/reload", {}, null)
                                    }
                                }
                            }

                            Rectangle {
                                width: (parent.width - 18 * hostWin.s) / 4
                                height: 46 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("⚙ Opcje", "⚙ Options", "⚙ Optionen", "⚙ Options", "⚙ Opciones")
                                    color: "#a8d8ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.drawerOpen = false
                                        if (compositor.isChildProfile) {
                                            compositor.bridgeRequest("POST", "/open-techapps", {}, null)
                                        } else {
                                            compositor.bridgeRequest("POST", "/open-settings", {}, null)
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: (parent.width - 18 * hostWin.s) / 4
                                height: 46 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#2d1826"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("✕ Zamknij", "✕ Close", "✕ Schließen", "✕ Fermer", "✕ Cerrar")
                                    color: "#ff6b81"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.bridgeRequest("POST", "/power/wake", {}, null)
                                        Qt.quit()
                                    }
                                }
                            }
                        }

                        // Child profile badge & PIN switch button (when in Child mode)
                        Rectangle {
                            visible: compositor.isChildProfile
                            width: parent.width
                            height: 44 * hostWin.s
                            radius: 12 * hostWin.s
                            color: "#0f2a24"
                            border.color: "#2ee59d"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                            Text {
                                anchors.centerIn: parent
                                text: compositor.t(
                                    "🛡 Profil Dziecko • Wyjdź (6-cyfrowy PIN)",
                                    "🛡 Child Profile • Exit (6-digit PIN)",
                                    "🛡 Kinderprofil • Beenden (6-stellige PIN)",
                                    "🛡 Profil Enfant • Quitter (PIN 6 chiffres)",
                                    "🛡 Perfil Niño • Salir (PIN 6 dígitos)"
                                )
                                color: "#2ee59d"
                                font.pixelSize: 12 * hostWin.s
                                font.bold: true
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: compositor.openGuardianPinModal()
                            }
                        }

                        // Open Tabs section
                        Text {
                            visible: compositor.openTabs.length > 0
                            text: compositor.t("OTWARTE KARTY", "OPEN TABS", "OFFENE TABS", "ONGLETS OUVERTS", "PESTAÑAS ABIERTAS") + " (" + compositor.openTabs.length + ")"
                            color: "#7f9bc2"
                            font.pixelSize: 11 * hostWin.s
                            font.bold: true
                        }

                        Repeater {
                            model: compositor.openTabs
                            delegate: Rectangle {
                                width: drawerCol.width
                                height: 46 * hostWin.s
                                radius: 10 * hostWin.s
                                color: modelData.active ? "#193556" : "#132036"
                                border.color: modelData.active ? "#00e5ff" : "#1e304d"
                                border.width: modelData.active ? hostWin.s : 0

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 6 * hostWin.s
                                    spacing: 8 * hostWin.s

                                    Text {
                                        width: parent.width - 44 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.title || compositor.displayHost(modelData.url)
                                        textFormat: Text.PlainText
                                        color: "#e6f1ff"
                                        font.pixelSize: 13 * hostWin.s
                                        elide: Text.ElideRight
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                compositor.drawerOpen = false
                                                compositor.bridgeRequest("POST", "/switchtab", { "id": modelData.id }, function() {
                                                    compositor.pollState()
                                                })
                                            }
                                            onPressAndHold: {
                                                compositor.openPageActionMenu(modelData.url, modelData.title, "")
                                            }
                                        }
                                    }

                                    Rectangle {
                                        visible: compositor.openTabs.length > 1
                                        width: 34 * hostWin.s
                                        height: 34 * hostWin.s
                                        radius: 8 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: "#22334f"
                                        Text {
                                            anchors.centerIn: parent
                                            text: "✕"
                                            color: "#9cb5d9"
                                            font.pixelSize: 13 * hostWin.s
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                compositor.bridgeRequest("POST", "/closetab", { "id": modelData.id }, function() {
                                                    compositor.pollState()
                                                })
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        // Clickable Bookmarks entry (opens interactive folders & websites manager)
                        Rectangle {
                            width: drawerCol.width
                            height: 52 * hostWin.s
                            radius: 12 * hostWin.s
                            color: bmEntryMa.pressed ? "#1b3457" : "#152540"
                            border.color: "#2b4b7a"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                            Row {
                                anchors.fill: parent
                                anchors.leftMargin: 12 * hostWin.s
                                anchors.rightMargin: 12 * hostWin.s
                                spacing: 10 * hostWin.s

                                Rectangle {
                                    width: 32 * hostWin.s
                                    height: 32 * hostWin.s
                                    radius: 10 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    color: "#11334d"
                                    border.color: "#00e5ff"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.4))

                                    Text {
                                        anchors.centerIn: parent
                                        text: "★"
                                        color: "#00e5ff"
                                        font.pixelSize: 15 * hostWin.s
                                        font.bold: true
                                    }
                                }

                                Column {
                                    width: parent.width - 70 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 1 * hostWin.s

                                    Text {
                                        width: parent.width
                                        text: compositor.t("Zakładki", "Bookmarks", "Lesezeichen", "Favoris", "Marcadores")
                                        color: "#e6f1ff"
                                        font.pixelSize: 14 * hostWin.s
                                        font.bold: true
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        width: parent.width
                                        text: (compositor.bookmarkFolders.length > 0
                                               ? (compositor.bookmarkFolders.length + " " + compositor.t("fold.", "folders") + " • ")
                                               : "")
                                              + compositor.savedBookmarks.length + " " + compositor.t("stron", "sites")
                                        color: "#7f9bc2"
                                        font.pixelSize: 11 * hostWin.s
                                        elide: Text.ElideRight
                                    }
                                }

                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "›"
                                    color: "#00e5ff"
                                    font.pixelSize: 20 * hostWin.s
                                    font.bold: true
                                }
                            }

                            MouseArea {
                                id: bmEntryMa
                                anchors.fill: parent
                                onClicked: compositor.openBookmarksManager()
                            }
                        }

                        // One-tap Mobile <-> Desktop Mode Toggle (true mobile UA + Client Hints + 385px CSS zoom)
                        Rectangle {
                            width: drawerCol.width
                            height: 46 * hostWin.s
                            radius: 12 * hostWin.s
                            color: vpToggleMa.pressed ? "#1b3457" : "#13223a"
                            border.color: compositor.viewportMode === "mobile" ? "#00e5ff" : "#3a5580"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                            Text {
                                anchors.left: parent.left
                                anchors.leftMargin: 12 * hostWin.s
                                anchors.right: vpPill.left
                                anchors.rightMargin: 8 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.viewportMode === "mobile"
                                      ? compositor.t("📱  Tryb mobilny", "📱  Mobile mode", "📱  Mobilmodus", "📱  Mode mobile", "📱  Modo móvil")
                                      : compositor.t("🖥  Tryb komputerowy", "🖥  Desktop mode", "🖥  Desktop-Modus", "🖥  Mode ordinateur", "🖥  Modo escritorio")
                                color: "#e6f1ff"
                                font.pixelSize: 13 * hostWin.s
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                id: vpPill
                                anchors.right: parent.right
                                anchors.rightMargin: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                width: vpPillLbl.implicitWidth + 18 * hostWin.s
                                height: 26 * hostWin.s
                                radius: 13 * hostWin.s
                                color: compositor.viewportMode === "mobile" ? "#0f334a" : "#1e2e4a"
                                border.color: compositor.viewportMode === "mobile" ? "#00e5ff" : "#5a79a8"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.4))

                                Text {
                                    id: vpPillLbl
                                    anchors.centerIn: parent
                                    text: compositor.viewportMode === "mobile"
                                          ? compositor.t("WŁĄCZONY", "ON")
                                          : compositor.t("DESKTOP", "DESKTOP")
                                    color: compositor.viewportMode === "mobile" ? "#00e5ff" : "#cfe4ff"
                                    font.pixelSize: 10 * hostWin.s
                                    font.bold: true
                                }
                            }

                            MouseArea {
                                id: vpToggleMa
                                anchors.fill: parent
                                onClicked: compositor.setViewportMode(compositor.viewportMode === "mobile" ? "desktop" : "mobile")
                            }
                        }
                    }
                }
            }

            // === Interactive Bookmarks & Folders Manager Sheet ===
            // Lets users browse, create, move, and delete bookmarks and folders directly inside the browser shell.
            // 3b. Interactive Bookmarks & Folders Manager Sheet
            Rectangle {
                id: bookmarksSheet
                z: 55
                visible: compositor.bookmarksSheetOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: (compositor.bmInputTarget.length > 0) ? parent.bottom : bottomNavBar.top
                anchors.bottomMargin: (compositor.bmInputTarget.length > 0) ? hostWin.activeKeyboardHeight : 0
                height: Math.min(
                    (compositor.bmInputTarget.length > 0 ? Math.max(180 * hostWin.s, hostWin.height - hostWin.activeKeyboardHeight - 20 * hostWin.s) : (hostWin.height * 0.78)),
                    Math.max(240 * hostWin.s, bmSheetCol.implicitHeight + 28 * hostWin.s)
                )
                color: "#0d1729"
                radius: 18 * hostWin.s

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 18 * hostWin.s
                    color: parent.color
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#00e5ff"
                }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 14 * hostWin.s
                    contentHeight: bmSheetCol.implicitHeight
                    clip: true

                    Column {
                        id: bmSheetCol
                        width: parent.width
                        spacing: 10 * hostWin.s

                        // Sheet header (Root title OR Folder breadcrumb + Close)
                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Rectangle {
                                visible: compositor.activeBookmarkFolder.length > 0 && compositor.bmFormMode.length === 0
                                width: 34 * hostWin.s
                                height: 34 * hostWin.s
                                radius: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: "‹"
                                    color: "#00e5ff"
                                    font.pixelSize: 20 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.activeBookmarkFolder = ""
                                        compositor.bmStatusToast = ""
                                    }
                                }
                            }

                            Text {
                                width: parent.width - (compositor.activeBookmarkFolder.length > 0 && compositor.bmFormMode.length === 0 ? 116 * hostWin.s : 44 * hostWin.s)
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.activeBookmarkFolder.length > 0
                                      ? ("📁  " + compositor.activeBookmarkFolder)
                                      : ("★  " + compositor.t("Zakładki", "Bookmarks", "Lesezeichen", "Favoris", "Marcadores"))
                                textFormat: Text.PlainText
                                color: "#e8f4ff"
                                font.pixelSize: 16 * hostWin.s
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            // Delete currently opened folder (moves its pages safely to root)
                            Rectangle {
                                visible: compositor.activeBookmarkFolder.length > 0 && !compositor.bookmarksReadOnly && compositor.bmFormMode.length === 0
                                width: 34 * hostWin.s
                                height: 34 * hostWin.s
                                radius: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#2d1826"
                                Text {
                                    anchors.centerIn: parent
                                    text: "🗑"
                                    color: "#ff6b81"
                                    font.pixelSize: 14 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.deleteFolderByName(compositor.activeBookmarkFolder)
                                }
                            }

                            Rectangle {
                                width: 34 * hostWin.s
                                height: 34 * hostWin.s
                                radius: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#1c2d4a"
                                Text {
                                    anchors.centerIn: parent
                                    text: "✕"
                                    color: "#cfe4ff"
                                    font.pixelSize: 14 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.closeAllOverlays()
                                }
                            }
                        }

                        // Status toast banner
                        Text {
                            visible: compositor.bmStatusToast.length > 0
                            width: parent.width
                            text: compositor.bmStatusToast
                            textFormat: Text.PlainText
                            color: "#2ee59d"
                            font.pixelSize: 12 * hostWin.s
                            wrapMode: Text.Wrap
                        }

                        // Quick action buttons (hidden in Child read-only mode or while editing form)
                        Row {
                            visible: !compositor.bookmarksReadOnly && compositor.bmFormMode.length === 0
                            width: parent.width
                            spacing: 6 * hostWin.s

                            Rectangle {
                                width: compositor.activeBookmarkFolder.length === 0
                                       ? (parent.width - 12 * hostWin.s) / 3
                                       : (parent.width - 6 * hostWin.s) / 2
                                height: 40 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#0f2e3d"
                                border.color: "#00e5ff"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("☆ Ta strona", "☆ This page")
                                    color: "#00e5ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.bookmarkCurrentPage()
                                }
                            }

                            Rectangle {
                                width: compositor.activeBookmarkFolder.length === 0
                                       ? (parent.width - 12 * hostWin.s) / 3
                                       : (parent.width - 6 * hostWin.s) / 2
                                height: 40 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#172742"
                                border.color: "#2d4c7a"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("+ Strona", "+ Page")
                                    color: "#e6f1ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.openAddPageForm()
                                }
                            }

                            Rectangle {
                                visible: compositor.activeBookmarkFolder.length === 0
                                width: (parent.width - 12 * hostWin.s) / 3
                                height: 40 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#122a27"
                                border.color: "#2ee59d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("+ Folder", "+ Folder")
                                    color: "#2ee59d"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.openNewFolderForm()
                                }
                            }
                        }

                        // FORM 1: Create New Folder
                        Column {
                            visible: compositor.bmFormMode === "new_folder"
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                text: compositor.t("Nowy folder zakładek", "New bookmark folder")
                                color: "#2ee59d"
                                font.pixelSize: 13 * hostWin.s
                                font.bold: true
                            }

                            Rectangle {
                                width: parent.width
                                height: 44 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#162540"
                                border.color: compositor.bmInputTarget === "folderName" ? "#00e5ff" : "#2c4670"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                                Text {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    verticalAlignment: Text.AlignVCenter
                                    text: compositor.bmFolderNameInput.length > 0
                                          ? (compositor.bmFolderNameInput + (compositor.bmInputTarget === "folderName" ? "|" : ""))
                                          : compositor.t("Nazwa folderu (np. Praca, Muzyka)...", "Folder name (e.g. Work, Music)...")
                                    textFormat: Text.PlainText
                                    color: compositor.bmFolderNameInput.length > 0 ? "#ffffff" : "#6c86ad"
                                    font.pixelSize: 14 * hostWin.s
                                    elide: Text.ElideLeft
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.bmInputTarget = "folderName"
                                }
                            }

                            Row {
                                width: parent.width
                                spacing: 8 * hostWin.s

                                Rectangle {
                                    width: (parent.width - 8 * hostWin.s) / 2
                                    height: 40 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: "#1b2b47"
                                    Text {
                                        anchors.centerIn: parent
                                        text: compositor.t("Anuluj", "Cancel")
                                        color: "#cfe4ff"
                                        font.pixelSize: 13 * hostWin.s
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            compositor.bmFormMode = ""
                                            compositor.bmInputTarget = ""
                                        }
                                    }
                                }

                                Rectangle {
                                    width: (parent.width - 8 * hostWin.s) / 2
                                    height: 40 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: "#2ee59d"
                                    Text {
                                        anchors.centerIn: parent
                                        text: compositor.t("Utwórz folder", "Create folder")
                                        color: "#06111f"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.submitBookmarkForm()
                                    }
                                }
                            }
                        }

                        // FORM 2: Add Website (standalone OR inside a folder)
                        Column {
                            visible: compositor.bmFormMode === "add_page"
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                text: compositor.t("Dodaj stronę internetową", "Add website")
                                color: "#00e5ff"
                                font.pixelSize: 13 * hostWin.s
                                font.bold: true
                            }

                            Rectangle {
                                width: parent.width
                                height: 42 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#162540"
                                border.color: compositor.bmInputTarget === "pageTitle" ? "#00e5ff" : "#2c4670"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                                Text {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    verticalAlignment: Text.AlignVCenter
                                    text: compositor.bmPageTitleInput.length > 0
                                          ? (compositor.bmPageTitleInput + (compositor.bmInputTarget === "pageTitle" ? "|" : ""))
                                          : compositor.t("Nazwa strony (opcjonalnie)...", "Page title (optional)...")
                                    textFormat: Text.PlainText
                                    color: compositor.bmPageTitleInput.length > 0 ? "#ffffff" : "#6c86ad"
                                    font.pixelSize: 13 * hostWin.s
                                    elide: Text.ElideLeft
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.bmInputTarget = "pageTitle"
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: 42 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#162540"
                                border.color: compositor.bmInputTarget === "pageUrl" ? "#00e5ff" : "#2c4670"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                                Text {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    verticalAlignment: Text.AlignVCenter
                                    text: compositor.bmPageUrlInput.length > 0
                                          ? (compositor.bmPageUrlInput + (compositor.bmInputTarget === "pageUrl" ? "|" : ""))
                                          : compositor.t("Adres URL (np. onet.pl)...", "URL (e.g. example.com)...")
                                    textFormat: Text.PlainText
                                    color: compositor.bmPageUrlInput.length > 0 ? "#ffffff" : "#6c86ad"
                                    font.pixelSize: 13 * hostWin.s
                                    elide: Text.ElideLeft
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.bmInputTarget = "pageUrl"
                                }
                            }

                            // Folder assignment chips (standalone root OR any existing folder)
                            Flow {
                                visible: compositor.bookmarkFolders.length > 0
                                width: parent.width
                                spacing: 6 * hostWin.s

                                Rectangle {
                                    height: 32 * hostWin.s
                                    width: noFldLbl.implicitWidth + 20 * hostWin.s
                                    radius: 16 * hostWin.s
                                    color: compositor.bmPageFolderChoice === "" ? "#0f334a" : "#15233b"
                                    border.color: compositor.bmPageFolderChoice === "" ? "#00e5ff" : "#284066"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                    Text {
                                        id: noFldLbl
                                        anchors.centerIn: parent
                                        text: compositor.t("Bez folderu", "No folder")
                                        color: compositor.bmPageFolderChoice === "" ? "#00e5ff" : "#9db8de"
                                        font.pixelSize: 11 * hostWin.s
                                        font.bold: compositor.bmPageFolderChoice === ""
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.bmPageFolderChoice = ""
                                    }
                                }

                                Repeater {
                                    model: compositor.bookmarkFolders
                                    delegate: Rectangle {
                                        height: 32 * hostWin.s
                                        width: Math.min(bmSheetCol.width, fldPickLbl.implicitWidth + 20 * hostWin.s)
                                        radius: 16 * hostWin.s
                                        color: compositor.bmPageFolderChoice === modelData.name ? "#11332c" : "#15233b"
                                        border.color: compositor.bmPageFolderChoice === modelData.name ? "#2ee59d" : "#284066"
                                        border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                        Text {
                                            id: fldPickLbl
                                            anchors.centerIn: parent
                                            text: "📁 " + modelData.name
                                            textFormat: Text.PlainText
                                            color: compositor.bmPageFolderChoice === modelData.name ? "#2ee59d" : "#cfe4ff"
                                            font.pixelSize: 11 * hostWin.s
                                            font.bold: compositor.bmPageFolderChoice === modelData.name
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: compositor.bmPageFolderChoice = modelData.name
                                        }
                                    }
                                }
                            }

                            Row {
                                width: parent.width
                                spacing: 8 * hostWin.s

                                Rectangle {
                                    width: (parent.width - 8 * hostWin.s) / 2
                                    height: 40 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: "#1b2b47"
                                    Text {
                                        anchors.centerIn: parent
                                        text: compositor.t("Anuluj", "Cancel")
                                        color: "#cfe4ff"
                                        font.pixelSize: 13 * hostWin.s
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            compositor.bmFormMode = ""
                                            compositor.bmInputTarget = ""
                                        }
                                    }
                                }

                                Rectangle {
                                    width: (parent.width - 8 * hostWin.s) / 2
                                    height: 40 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: "#00c8e8"
                                    Text {
                                        anchors.centerIn: parent
                                        text: compositor.t("Zapisz stronę", "Save page")
                                        color: "#06111f"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.submitBookmarkForm()
                                    }
                                }
                            }
                        }

                        // FORM 3: Move Bookmark to Folder (or back to standalone list)
                        Column {
                            visible: compositor.bmFormMode === "move_page" && compositor.bmMoveTarget !== null
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                width: parent.width
                                text: compositor.t("Przenieś stronę: ", "Move page: ") + (compositor.bmMoveTarget ? compositor.bmMoveTarget.title : "")
                                textFormat: Text.PlainText
                                color: "#00e5ff"
                                font.pixelSize: 13 * hostWin.s
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                width: parent.width
                                height: 42 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#152540"
                                border.color: "#00e5ff"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("🌐 Bez folderu (lista główna)", "🌐 No folder (main list)")
                                    color: "#e6f1ff"
                                    font.pixelSize: 13 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        if (compositor.bmMoveTarget) {
                                            compositor.moveBookmarkToFolder(compositor.bmMoveTarget.id, "")
                                        }
                                    }
                                }
                            }

                            Repeater {
                                model: compositor.bookmarkFolders
                                delegate: Rectangle {
                                    width: bmSheetCol.width
                                    height: 42 * hostWin.s
                                    radius: 10 * hostWin.s
                                    color: "#122a27"
                                    border.color: "#2ee59d"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                    Text {
                                        anchors.centerIn: parent
                                        text: "📁  " + modelData.name
                                        textFormat: Text.PlainText
                                        color: "#2ee59d"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: {
                                            if (compositor.bmMoveTarget) {
                                                compositor.moveBookmarkToFolder(compositor.bmMoveTarget.id, modelData.name)
                                            }
                                        }
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: 38 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#1b2b47"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("Anuluj", "Cancel")
                                    color: "#cfe4ff"
                                    font.pixelSize: 12 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.bmFormMode = ""
                                        compositor.bmMoveTarget = null
                                    }
                                }
                            }
                        }

                        // FORM 4: Pick Bookmark Destination (from Long-Press -> Add to Bookmarks)
                        Column {
                            visible: compositor.bmFormMode === "save_target"
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                width: parent.width
                                text: compositor.t("Gdzie dodać stronę?", "Where should this page be saved?")
                                color: "#00e5ff"
                                font.pixelSize: 14 * hostWin.s
                                font.bold: true
                            }

                            Rectangle {
                                width: parent.width
                                height: 48 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#122138"
                                border.color: "#24406b"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Column {
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 1 * hostWin.s

                                    Text {
                                        width: parent.width
                                        text: compositor.bmPageTitleInput || compositor.displayHost(compositor.bmPageUrlInput)
                                        textFormat: Text.PlainText
                                        color: "#ffffff"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        width: parent.width
                                        text: compositor.bmPageUrlInput
                                        textFormat: Text.PlainText
                                        color: "#7f9bc2"
                                        font.pixelSize: 10 * hostWin.s
                                        elide: Text.ElideRight
                                    }
                                }
                            }

                            // Option A: Save as standalone website on main list
                            Rectangle {
                                width: parent.width
                                height: 46 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#0f2e3d"
                                border.color: "#00e5ff"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.6))
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("🌐 Dodaj jako osobny element", "🌐 Add as standalone page")
                                    color: "#00e5ff"
                                    font.pixelSize: 13 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.savePendingBookmarkToFolder("")
                                }
                            }

                            // Option B: Pick any existing folder
                            Text {
                                visible: compositor.bookmarkFolders.length > 0
                                text: compositor.t("LUB WYBIERZ FOLDER:", "OR CHOOSE A FOLDER:")
                                color: "#7f9bc2"
                                font.pixelSize: 11 * hostWin.s
                                font.bold: true
                            }

                            Repeater {
                                model: compositor.bmFormMode === "save_target" ? compositor.bookmarkFolders : []
                                delegate: Rectangle {
                                    width: bmSheetCol.width
                                    height: 44 * hostWin.s
                                    radius: 12 * hostWin.s
                                    color: "#122a27"
                                    border.color: "#2ee59d"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                    Text {
                                        anchors.left: parent.left
                                        anchors.leftMargin: 14 * hostWin.s
                                        anchors.right: pickCntBadge.left
                                        anchors.rightMargin: 8 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "📁  " + modelData.name
                                        textFormat: Text.PlainText
                                        color: "#2ee59d"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                        elide: Text.ElideRight
                                    }

                                    Rectangle {
                                        id: pickCntBadge
                                        anchors.right: parent.right
                                        anchors.rightMargin: 12 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        width: 28 * hostWin.s
                                        height: 22 * hostWin.s
                                        radius: 11 * hostWin.s
                                        color: "#1b3a4f"
                                        Text {
                                            anchors.centerIn: parent
                                            text: String(modelData.count || 0)
                                            color: "#e6f1ff"
                                            font.pixelSize: 11 * hostWin.s
                                            font.bold: true
                                        }
                                    }

                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.savePendingBookmarkToFolder(modelData.name)
                                    }
                                }
                            }

                            // Option C: Create a brand-new folder and drop the page directly inside
                            Rectangle {
                                width: parent.width
                                height: 42 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#152540"
                                border.color: "#2ee59d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("+ Nowy folder i wklej tutaj", "+ New folder & save here")
                                    color: "#2ee59d"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.bmPendingSaveAfterNewFolder = true
                                        compositor.bmFormMode = "new_folder"
                                        compositor.bmFolderNameInput = ""
                                        compositor.bmInputTarget = "folderName"
                                    }
                                }
                            }

                            Rectangle {
                                width: parent.width
                                height: 38 * hostWin.s
                                radius: 10 * hostWin.s
                                color: "#1b2b47"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("Anuluj", "Cancel")
                                    color: "#cfe4ff"
                                    font.pixelSize: 12 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.bmFormMode = ""
                                        compositor.bmPendingSaveAfterNewFolder = false
                                    }
                                }
                            }
                        }

                        // BROWSE MODE: Folders (when at root)
                        Text {
                            visible: compositor.bmFormMode.length === 0 && compositor.activeBookmarkFolder.length === 0 && compositor.bookmarkFolders.length > 0
                            text: compositor.t("FOLDERY", "FOLDERS", "ORDNER", "DOSSIERS", "CARPETAS")
                            color: "#7f9bc2"
                            font.pixelSize: 11 * hostWin.s
                            font.bold: true
                        }

                        Repeater {
                            model: (compositor.bmFormMode.length === 0 && compositor.activeBookmarkFolder.length === 0) ? compositor.bookmarkFolders : []
                            delegate: Rectangle {
                                width: bmSheetCol.width
                                height: 48 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#122638"
                                border.color: "#254d63"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Text {
                                    id: fldIcon
                                    anchors.left: parent.left
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "📁"
                                    font.pixelSize: 16 * hostWin.s
                                }

                                Text {
                                    anchors.left: fldIcon.right
                                    anchors.leftMargin: 10 * hostWin.s
                                    anchors.right: fldRightRow.left
                                    anchors.rightMargin: 8 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: modelData.name
                                    textFormat: Text.PlainText
                                    color: "#e8f4ff"
                                    font.pixelSize: 14 * hostWin.s
                                    font.bold: true
                                    elide: Text.ElideRight
                                }

                                Row {
                                    id: fldRightRow
                                    anchors.right: parent.right
                                    anchors.rightMargin: 12 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 8 * hostWin.s

                                    Rectangle {
                                        width: 28 * hostWin.s
                                        height: 22 * hostWin.s
                                        radius: 11 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        color: "#1b3a4f"
                                        Text {
                                            anchors.centerIn: parent
                                            text: String(modelData.count || 0)
                                            color: "#2ee59d"
                                            font.pixelSize: 11 * hostWin.s
                                            font.bold: true
                                        }
                                    }

                                    Text {
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "›"
                                        color: "#7f9bc2"
                                        font.pixelSize: 18 * hostWin.s
                                    }
                                }

                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.activeBookmarkFolder = modelData.name
                                        compositor.bmStatusToast = ""
                                    }
                                }
                            }
                        }

                        // BROWSE MODE: Websites (standalone at root OR inside activeBookmarkFolder)
                        Text {
                            visible: compositor.bmFormMode.length === 0
                            text: compositor.activeBookmarkFolder.length > 0
                                  ? compositor.t("STRONY W FOLDERZE", "PAGES IN FOLDER")
                                  : compositor.t("STRONY INTERNETOWE", "WEBSITES", "WEBSEITEN", "SITES WEB", "SITIOS WEB")
                            color: "#7f9bc2"
                            font.pixelSize: 11 * hostWin.s
                            font.bold: true
                        }

                        Repeater {
                            model: compositor.bmFormMode.length === 0
                                   ? (compositor.activeBookmarkFolder.length > 0
                                      ? (compositor.folderBookmarks[compositor.activeBookmarkFolder] || [])
                                      : compositor.rootBookmarks)
                                   : []
                            delegate: Rectangle {
                                id: bmCard
                                width: bmSheetCol.width
                                height: 52 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#14223a"
                                border.color: "#22385c"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Rectangle {
                                    id: bmBadge
                                    anchors.left: parent.left
                                    anchors.leftMargin: 10 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 30 * hostWin.s
                                    height: 30 * hostWin.s
                                    radius: 15 * hostWin.s
                                    color: "#1b3357"
                                    Text {
                                        anchors.centerIn: parent
                                        text: (modelData.title && modelData.title.length > 0) ? modelData.title.slice(0, 1).toUpperCase() : "🌐"
                                        color: "#00e5ff"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                    }
                                }

                                Column {
                                    id: bmTextCol
                                    anchors.left: bmBadge.right
                                    anchors.leftMargin: 10 * hostWin.s
                                    anchors.right: bmActionsRow.left
                                    anchors.rightMargin: 8 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 1 * hostWin.s
                                    clip: true

                                    Text {
                                        width: parent.width
                                        text: modelData.title || compositor.displayHost(modelData.url)
                                        textFormat: Text.PlainText
                                        color: "#e6f1ff"
                                        font.pixelSize: 13 * hostWin.s
                                        font.bold: true
                                        elide: Text.ElideRight
                                    }

                                    Text {
                                        width: parent.width
                                        text: compositor.displayHost(modelData.url)
                                        textFormat: Text.PlainText
                                        color: "#7f9bc2"
                                        font.pixelSize: 10 * hostWin.s
                                        elide: Text.ElideRight
                                    }
                                }

                                // Tap anywhere on left/text area to open; long-press for Copy / Move / Bookmarks actions
                                MouseArea {
                                    anchors.left: parent.left
                                    anchors.right: bmActionsRow.left
                                    anchors.top: parent.top
                                    anchors.bottom: parent.bottom
                                    onClicked: compositor.navigateTo(modelData.url)
                                    onPressAndHold: compositor.openPageActionMenu(modelData.url, modelData.title, modelData.id)
                                }

                                // Action buttons pinned strictly to the far right edge
                                Row {
                                    id: bmActionsRow
                                    anchors.right: parent.right
                                    anchors.rightMargin: 8 * hostWin.s
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 6 * hostWin.s

                                    Rectangle {
                                        visible: !compositor.bookmarksReadOnly && (compositor.bookmarkFolders.length > 0 || compositor.activeBookmarkFolder.length > 0)
                                        width: 32 * hostWin.s
                                        height: 32 * hostWin.s
                                        radius: 8 * hostWin.s
                                        color: "#1b304d"
                                        Text {
                                            anchors.centerIn: parent
                                            text: "📁"
                                            font.pixelSize: 13 * hostWin.s
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: {
                                                compositor.bmMoveTarget = modelData
                                                compositor.bmFormMode = "move_page"
                                                compositor.bmInputTarget = ""
                                            }
                                        }
                                    }

                                    Rectangle {
                                        visible: !compositor.bookmarksReadOnly
                                        width: 32 * hostWin.s
                                        height: 32 * hostWin.s
                                        radius: 8 * hostWin.s
                                        color: "#2b1b2a"
                                        Text {
                                            anchors.centerIn: parent
                                            text: "✕"
                                            color: "#ff8aa0"
                                            font.pixelSize: 12 * hostWin.s
                                        }
                                        MouseArea {
                                            anchors.fill: parent
                                            onClicked: compositor.deleteBookmarkById(modelData.id)
                                        }
                                    }
                                }
                            }
                        }

                        // Empty state hint
                        Text {
                            visible: compositor.bmFormMode.length === 0 && (
                                compositor.activeBookmarkFolder.length > 0
                                    ? ((compositor.folderBookmarks[compositor.activeBookmarkFolder] || []).length === 0)
                                    : (compositor.rootBookmarks.length === 0 && compositor.bookmarkFolders.length === 0)
                            )
                            width: parent.width
                            text: compositor.activeBookmarkFolder.length > 0
                                  ? compositor.t("Folder jest pusty. Kliknij «☆ Ta strona» lub «+ Strona», aby dodać strony.", "Folder is empty. Tap '☆ This page' or '+ Page' to add websites.")
                                  : compositor.t("Brak zakładek. Dodaj stronę lub utwórz folder.", "No bookmarks yet. Add a page or create a folder.")
                            color: "#7f9bc2"
                            font.pixelSize: 12 * hostWin.s
                            wrapMode: Text.Wrap
                        }
                    }
                }
            }

            // === Long-Press Website Action Menu & Toast Feedback ===
            // Offers quick link copy, bookmark destination picker, and transient status toasts.
            // 3c. Long-Press Website Action Menu (Copy / Add to Bookmarks -> Folder or Standalone)
            Rectangle {
                id: pageActionSheet
                z: 65
                visible: compositor.pageActionOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: bottomNavBar.top
                height: pageActCol.implicitHeight + 28 * hostWin.s
                color: "#0d1729"
                radius: 18 * hostWin.s

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 18 * hostWin.s
                    color: parent.color
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#00e5ff"
                }

                Column {
                    id: pageActCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 14 * hostWin.s
                    spacing: 10 * hostWin.s

                    Rectangle {
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: 44 * hostWin.s
                        height: 4 * hostWin.s
                        radius: 2 * hostWin.s
                        color: "#38527a"
                    }

                    Column {
                        width: parent.width
                        spacing: 2 * hostWin.s

                        Text {
                            width: parent.width
                            text: compositor.pageActionTitle || compositor.displayHost(compositor.pageActionUrl)
                            textFormat: Text.PlainText
                            color: "#e8f4ff"
                            font.pixelSize: 15 * hostWin.s
                            font.bold: true
                            elide: Text.ElideRight
                        }

                        Text {
                            width: parent.width
                            text: compositor.pageActionUrl
                            textFormat: Text.PlainText
                            color: "#7f9bc2"
                            font.pixelSize: 11 * hostWin.s
                            elide: Text.ElideRight
                        }
                    }

                    // Action 1: Copy URL
                    Rectangle {
                        width: parent.width
                        height: 48 * hostWin.s
                        radius: 12 * hostWin.s
                        color: copyActMa.pressed ? "#1d3559" : "#152540"
                        border.color: "#2b4b7a"
                        border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 16 * hostWin.s
                            anchors.verticalCenter: parent.verticalCenter
                            text: compositor.t("📋  Kopiuj adres", "📋  Copy link", "📋  Link kopieren", "📋  Copier le lien", "📋  Copiar enlace")
                            color: "#e6f1ff"
                            font.pixelSize: 14 * hostWin.s
                            font.bold: true
                        }
                        MouseArea {
                            id: copyActMa
                            anchors.fill: parent
                            onClicked: {
                                var u = compositor.pageActionUrl
                                compositor.pageActionOpen = false
                                compositor.copyTextToClipboard(u)
                            }
                        }
                    }

                    // Action 2: Add to Bookmarks (immediately opens Bookmarks destination picker)
                    Rectangle {
                        visible: !compositor.isChildProfile
                        width: parent.width
                        height: 48 * hostWin.s
                        radius: 12 * hostWin.s
                        color: addBmActMa.pressed ? "#144257" : "#0f2e3d"
                        border.color: "#00e5ff"
                        border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 16 * hostWin.s
                            anchors.verticalCenter: parent.verticalCenter
                            text: compositor.pageActionBookmarkId.length > 0
                                  ? compositor.t("📁  Przenieś do folderu / zakładek", "📁  Move to folder / bookmarks")
                                  : compositor.t("★  Dodaj do zakładek", "★  Add to Bookmarks", "★  Zu Lesezeichen hinzufügen", "★  Ajouter aux favoris", "★  Añadir a marcadores")
                            color: "#00e5ff"
                            font.pixelSize: 14 * hostWin.s
                            font.bold: true
                        }
                        MouseArea {
                            id: addBmActMa
                            anchors.fill: parent
                            onClicked: {
                                compositor.openBookmarkDestinationPicker(compositor.pageActionUrl, compositor.pageActionTitle)
                            }
                        }
                    }

                    // Cancel
                    Rectangle {
                        width: parent.width
                        height: 42 * hostWin.s
                        radius: 12 * hostWin.s
                        color: "#1a2942"
                        Text {
                            anchors.centerIn: parent
                            text: compositor.t("Anuluj", "Cancel", "Abbrechen", "Annuler", "Cancelar")
                            color: "#9db8de"
                            font.pixelSize: 13 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.pageActionOpen = false
                        }
                    }
                }
            }

            // === Quick 3-Dots Popover Menu (Historia, Zakładki, Hasła, Import/Eksport) ===
            // Anchored directly above the 3-dots button in bottomNavBar with crisp cyan vector icons.
            Item {
                id: quickMenuPopup
                z: 70
                visible: compositor.quickMenuOpen && bottomNavBar.visible
                anchors.right: parent.right
                anchors.rightMargin: 12 * hostWin.s
                anchors.bottom: bottomNavBar.top
                anchors.bottomMargin: 8 * hostWin.s
                width: Math.min(parent.width - 24 * hostWin.s, 158 * hostWin.s)
                height: quickMenuCard.height + 7 * hostWin.s

                // Soft ambient shadow behind floating popover card
                Rectangle {
                    x: 2 * hostWin.s
                    y: 4 * hostWin.s
                    width: quickMenuCard.width
                    height: quickMenuCard.height
                    radius: quickMenuCard.radius
                    color: "#44030a18"
                }

                // Downward pointer caret centered directly above the 3-dots toolbar button
                Rectangle {
                    width: 12 * hostWin.s
                    height: 12 * hostWin.s
                    rotation: 45
                    anchors.right: parent.right
                    anchors.rightMargin: 57 * hostWin.s
                    anchors.bottom: parent.bottom
                    anchors.bottomMargin: 2 * hostWin.s
                    color: "#0a1a2e"
                    border.color: "#6b5a94c4"
                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                }

                // Main rounded popover card
                Rectangle {
                    id: quickMenuCard
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: quickMenuCol.implicitHeight + 10 * hostWin.s
                    radius: 10 * hostWin.s
                    border.color: "#6b5a94c4"
                    border.width: Math.max(1, Math.round(hostWin.s * 0.55))
                    gradient: Gradient {
                        GradientStop { position: 0.0; color: "#122a45" }
                        GradientStop { position: 1.0; color: "#0a1a2e" }
                    }

                    // Mask top half of the rotated caret border seam cleanly inside card bottom
                    Rectangle {
                        width: 16 * hostWin.s
                        height: 6 * hostWin.s
                        anchors.right: parent.right
                        anchors.rightMargin: 55 * hostWin.s
                        anchors.bottom: parent.bottom
                        anchors.bottomMargin: Math.max(1, Math.round(hostWin.s * 0.55))
                        color: "#0a1a2e"
                    }

                    Column {
                        id: quickMenuCol
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: 0

                        Repeater {
                            model: [
                                {
                                    "id": "history",
                                    "label": compositor.t("Historia", "History", "Verlauf", "Historique", "Historial")
                                },
                                {
                                    "id": "bookmarks",
                                    "label": compositor.t("Zakładki", "Bookmarks", "Lesezeichen", "Favoris", "Marcadores")
                                },
                                {
                                    "id": "passwords",
                                    "label": compositor.t("Hasła", "Passwords", "Passwörter", "Mots de passe", "Contraseñas")
                                },
                                {
                                    "id": "import_export",
                                    "label": compositor.t("Import/Eksport", "Import/Export", "Import/Export", "Import/Export", "Importar/Exportar")
                                }
                            ]

                            delegate: Item {
                                width: quickMenuCol.width
                                height: 37 * hostWin.s

                                Rectangle {
                                    visible: index > 0
                                    anchors.top: parent.top
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.leftMargin: 10 * hostWin.s
                                    anchors.rightMargin: 10 * hostWin.s
                                    height: Math.max(1, Math.round(hostWin.s * 0.4))
                                    color: "#2982afd7"
                                }

                                Rectangle {
                                    anchors.fill: parent
                                    anchors.margins: 2 * hostWin.s
                                    radius: 7 * hostWin.s
                                    color: qmItemMa.pressed ? "#2200e5ff" : "transparent"
                                }

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    spacing: 10 * hostWin.s

                                    Canvas {
                                        id: qmIcon
                                        width: 17 * hostWin.s
                                        height: 17 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        visible: quickMenuPopup.visible
                                        property string iconKind: modelData.id
                                        property bool paintedOnce: false
                                        onVisibleChanged: {
                                            if (visible && !paintedOnce) {
                                                paintedOnce = true
                                                requestPaint()
                                            }
                                        }
                                        onWidthChanged: if (visible) requestPaint()
                                        onPaint: {
                                            var ctx = getContext("2d")
                                            ctx.reset()
                                            var w = width
                                            var h = height
                                            ctx.strokeStyle = "#70def5"
                                            ctx.lineWidth = Math.max(1.5, 1.45 * hostWin.s)
                                            ctx.lineCap = "round"
                                            ctx.lineJoin = "round"

                                            if (iconKind === "history") {
                                                var cx = w * 0.53
                                                var cy = h * 0.50
                                                var r = w * 0.36
                                                ctx.beginPath()
                                                ctx.arc(cx, cy, r, -Math.PI * 0.85, Math.PI * 0.92, false)
                                                ctx.stroke()
                                                // Counter-clockwise arrowhead
                                                ctx.beginPath()
                                                ctx.moveTo(w * 0.14, h * 0.28)
                                                ctx.lineTo(w * 0.19, h * 0.46)
                                                ctx.lineTo(w * 0.36, h * 0.40)
                                                ctx.stroke()
                                                // Clock hands
                                                ctx.beginPath()
                                                ctx.moveTo(cx, cy - r * 0.48)
                                                ctx.lineTo(cx, cy)
                                                ctx.lineTo(cx + r * 0.38, cy + r * 0.24)
                                                ctx.stroke()
                                            } else if (iconKind === "bookmarks") {
                                                ctx.beginPath()
                                                ctx.moveTo(w * 0.24, h * 0.16)
                                                ctx.lineTo(w * 0.76, h * 0.16)
                                                ctx.lineTo(w * 0.76, h * 0.86)
                                                ctx.lineTo(w * 0.50, h * 0.68)
                                                ctx.lineTo(w * 0.24, h * 0.86)
                                                ctx.closePath()
                                                ctx.stroke()
                                            } else if (iconKind === "passwords") {
                                                // Key head ring
                                                ctx.beginPath()
                                                ctx.arc(w * 0.50, h * 0.33, w * 0.20, 0, Math.PI * 2, false)
                                                ctx.stroke()
                                                // Key shaft + teeth
                                                ctx.beginPath()
                                                ctx.moveTo(w * 0.50, h * 0.53)
                                                ctx.lineTo(w * 0.50, h * 0.88)
                                                ctx.moveTo(w * 0.50, h * 0.70)
                                                ctx.lineTo(w * 0.67, h * 0.70)
                                                ctx.moveTo(w * 0.50, h * 0.84)
                                                ctx.lineTo(w * 0.64, h * 0.84)
                                                ctx.stroke()
                                            } else if (iconKind === "import_export") {
                                                // Up arrow (left)
                                                ctx.beginPath()
                                                ctx.moveTo(w * 0.32, h * 0.82)
                                                ctx.lineTo(w * 0.32, h * 0.20)
                                                ctx.moveTo(w * 0.17, h * 0.36)
                                                ctx.lineTo(w * 0.32, h * 0.20)
                                                ctx.lineTo(w * 0.47, h * 0.36)
                                                ctx.stroke()
                                                // Down arrow (right)
                                                ctx.beginPath()
                                                ctx.moveTo(w * 0.68, h * 0.18)
                                                ctx.lineTo(w * 0.68, h * 0.80)
                                                ctx.moveTo(w * 0.53, h * 0.64)
                                                ctx.lineTo(w * 0.68, h * 0.80)
                                                ctx.lineTo(w * 0.83, h * 0.64)
                                                ctx.stroke()
                                            }
                                        }
                                    }

                                    Text {
                                        width: parent.width - 28 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.label
                                        color: "#eff7ff"
                                        font.pixelSize: 13.5 * hostWin.s
                                        elide: Text.ElideRight
                                    }
                                }

                                MouseArea {
                                    id: qmItemMa
                                    anchors.fill: parent
                                    onClicked: {
                                        if (modelData.id === "history") {
                                            compositor.openHistorySheet()
                                        } else if (modelData.id === "bookmarks") {
                                            compositor.openBookmarksManager()
                                        } else if (modelData.id === "passwords") {
                                            compositor.openPasswordsVault()
                                        } else if (modelData.id === "import_export") {
                                            compositor.openImportExportSheet()
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // === Browsing History Sheet ===
            // Displays recent browsing history from Chromium SQLite DB + current session with 1-tap open and clear.
            Rectangle {
                id: historySheet
                z: 58
                visible: compositor.historySheetOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: bottomNavBar.top
                height: Math.min(hostWin.height * 0.74, Math.max(220 * hostWin.s, historyCol.implicitHeight + 28 * hostWin.s))
                color: "#0d1729"
                radius: 18 * hostWin.s

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 18 * hostWin.s
                    color: parent.color
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#00e5ff"
                }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 14 * hostWin.s
                    contentHeight: historyCol.implicitHeight
                    clip: true

                    Column {
                        id: historyCol
                        width: parent.width
                        spacing: 10 * hostWin.s

                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                width: parent.width - ((compositor.historyItems.length > 0 && !compositor.historyReadOnly && !compositor.isChildProfile) ? 124 * hostWin.s : 44 * hostWin.s)
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.t("Historia", "History", "Verlauf", "Historique", "Historial")
                                color: "#e8f4ff"
                                font.pixelSize: 16 * hostWin.s
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                visible: compositor.historyItems.length > 0 && !compositor.historyReadOnly && !compositor.isChildProfile
                                width: 76 * hostWin.s
                                height: 32 * hostWin.s
                                radius: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: clearHistMa.pressed ? "#472133" : "#2d1826"
                                border.color: "#ff6b81"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.4))

                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("Wyczyść", "Clear", "Löschen", "Effacer", "Borrar")
                                    color: "#ff6b81"
                                    font.pixelSize: 11 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    id: clearHistMa
                                    anchors.fill: parent
                                    onClicked: compositor.clearBrowsingHistory()
                                }
                            }

                            Rectangle {
                                width: 34 * hostWin.s
                                height: 34 * hostWin.s
                                radius: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: "✕"
                                    color: "#9cb5d9"
                                    font.pixelSize: 14 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.historySheetOpen = false
                                }
                            }
                        }

                        Text {
                            visible: compositor.historyItems.length === 0
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            topPadding: 20 * hostWin.s
                            bottomPadding: 20 * hostWin.s
                            text: compositor.t("Brak zapisanej historii przeglądania", "No browsing history yet", "Noch kein Verlauf vorhanden", "Aucun historique pour le moment", "Sin historial todavía")
                            color: "#7f9bc2"
                            font.pixelSize: 13 * hostWin.s
                        }

                        Repeater {
                            model: compositor.historyItems
                            delegate: Rectangle {
                                width: historyCol.width
                                height: 52 * hostWin.s
                                radius: 12 * hostWin.s
                                color: histItemMa.pressed ? "#1b3457" : "#132036"
                                border.color: "#1e304d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.4))

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    spacing: 8 * hostWin.s

                                    Column {
                                        width: parent.width - 68 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 2 * hostWin.s

                                        Text {
                                            width: parent.width
                                            text: modelData.title || compositor.displayHost(modelData.url)
                                            textFormat: Text.PlainText
                                            color: "#e6f1ff"
                                            font.pixelSize: 13 * hostWin.s
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width
                                            text: compositor.displayHost(modelData.url)
                                            textFormat: Text.PlainText
                                            color: "#7f9bc2"
                                            font.pixelSize: 11 * hostWin.s
                                            elide: Text.ElideRight
                                        }
                                    }

                                    Text {
                                        width: 58 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        horizontalAlignment: Text.AlignRight
                                        text: compositor.formatHistoryTime(modelData.visitedAt)
                                        color: "#6b88b0"
                                        font.pixelSize: 10 * hostWin.s
                                    }
                                }

                                MouseArea {
                                    id: histItemMa
                                    anchors.fill: parent
                                    onClicked: compositor.navigateTo(modelData.url)
                                    onPressAndHold: compositor.openPageActionMenu(modelData.url, modelData.title, "")
                                }
                            }
                        }
                    }
                }
            }

            // === Import / Export Sheet ===
            // Provides 1-tap Netscape HTML bookmark export, HTML/JSON bookmark import from Downloads/Documents,
            // and direct access to encrypted Password Vault CSV import/export.
            Rectangle {
                id: importExportSheet
                z: 58
                visible: compositor.importExportSheetOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: bottomNavBar.top
                height: Math.min(hostWin.height * 0.74, Math.max(240 * hostWin.s, ieCol.implicitHeight + 28 * hostWin.s))
                color: "#0d1729"
                radius: 18 * hostWin.s

                Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 18 * hostWin.s
                    color: parent.color
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#00e5ff"
                }

                Flickable {
                    anchors.fill: parent
                    anchors.margins: 14 * hostWin.s
                    contentHeight: ieCol.implicitHeight
                    clip: true

                    Column {
                        id: ieCol
                        width: parent.width
                        spacing: 10 * hostWin.s

                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                width: parent.width - 44 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.t("Import/Eksport", "Import/Export", "Import/Export", "Import/Export", "Importar/Exportar")
                                color: "#e8f4ff"
                                font.pixelSize: 16 * hostWin.s
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                width: 34 * hostWin.s
                                height: 34 * hostWin.s
                                radius: 10 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: "✕"
                                    color: "#9cb5d9"
                                    font.pixelSize: 14 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.importExportSheetOpen = false
                                }
                            }
                        }

                        Rectangle {
                            visible: compositor.importExportToast.length > 0
                            width: parent.width
                            height: ieToastLbl.implicitHeight + 16 * hostWin.s
                            radius: 10 * hostWin.s
                            color: "#0f2e3d"
                            border.color: "#00e5ff"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                            Text {
                                id: ieToastLbl
                                anchors.fill: parent
                                anchors.margins: 8 * hostWin.s
                                text: compositor.importExportToast
                                color: "#e8f6ff"
                                font.pixelSize: 12 * hostWin.s
                                wrapMode: Text.Wrap
                            }
                        }

                        // Export Bookmarks to Netscape HTML
                        Rectangle {
                            width: parent.width
                            height: 50 * hostWin.s
                            radius: 12 * hostWin.s
                            color: expBmMa.pressed ? "#144257" : "#0f2e3d"
                            border.color: "#00e5ff"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                            Column {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: 14 * hostWin.s
                                anchors.rightMargin: 14 * hostWin.s
                                spacing: 1 * hostWin.s

                                Text {
                                    width: parent.width
                                    text: compositor.t("Eksportuj zakładki (HTML)", "Export bookmarks (HTML)")
                                    color: "#00e5ff"
                                    font.pixelSize: 13.5 * hostWin.s
                                    font.bold: true
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: parent.width
                                    text: compositor.t("Zapisze plik kompatybilny z Chrome/Firefox w Downloads", "Saves Chrome/Firefox-compatible file to Downloads")
                                    color: "#8fb3d4"
                                    font.pixelSize: 10.5 * hostWin.s
                                    elide: Text.ElideRight
                                }
                            }

                            MouseArea {
                                id: expBmMa
                                anchors.fill: parent
                                onClicked: compositor.exportBookmarksHtml()
                            }
                        }

                        // Open Encrypted Password Vault for CSV Import / Export
                        Rectangle {
                            width: parent.width
                            height: 50 * hostWin.s
                            radius: 12 * hostWin.s
                            color: pwIeMa.pressed ? "#1b3457" : "#152540"
                            border.color: "#2b4b7a"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                            Column {
                                anchors.left: parent.left
                                anchors.right: parent.right
                                anchors.verticalCenter: parent.verticalCenter
                                anchors.leftMargin: 14 * hostWin.s
                                anchors.rightMargin: 14 * hostWin.s
                                spacing: 1 * hostWin.s

                                Text {
                                    width: parent.width
                                    text: compositor.t("Import / Eksport haseł (CSV — Sejf AES-256)", "Import / Export passwords (CSV — AES-256 Vault)")
                                    color: "#e6f1ff"
                                    font.pixelSize: 13 * hostWin.s
                                    font.bold: true
                                    elide: Text.ElideRight
                                }
                                Text {
                                    width: parent.width
                                    text: compositor.t("Wymaga odblokowania sejfu hasłem głównym", "Requires unlocking vault with master password")
                                    color: "#7f9bc2"
                                    font.pixelSize: 10.5 * hostWin.s
                                    elide: Text.ElideRight
                                }
                            }

                            MouseArea {
                                id: pwIeMa
                                anchors.fill: parent
                                onClicked: compositor.openPasswordsVault()
                            }
                        }

                        // Detected Bookmark Import Files in Downloads / Documents
                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Text {
                                width: parent.width - 78 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.t("IMPORTUJ ZAKŁADKI (DOWNLOADS / DOCUMENTS)", "IMPORT BOOKMARKS (DOWNLOADS / DOCUMENTS)")
                                color: "#7f9bc2"
                                font.pixelSize: 10.5 * hostWin.s
                                font.bold: true
                                elide: Text.ElideRight
                            }

                            Rectangle {
                                width: 68 * hostWin.s
                                height: 26 * hostWin.s
                                radius: 8 * hostWin.s
                                color: "#172742"
                                Text {
                                    anchors.centerIn: parent
                                    text: compositor.t("↻ Odśwież", "↻ Refresh")
                                    color: "#a8d8ff"
                                    font.pixelSize: 10.5 * hostWin.s
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.loadImportCandidates()
                                }
                            }
                        }

                        Text {
                            visible: compositor.importCandidates.length === 0
                            width: parent.width
                            text: compositor.t("Brak plików .html lub .json w folderach Downloads / Documents.", "No .html or .json bookmark files found in Downloads / Documents.")
                            color: "#7f9bc2"
                            font.pixelSize: 12 * hostWin.s
                            wrapMode: Text.Wrap
                        }

                        Repeater {
                            model: compositor.importCandidates
                            delegate: Rectangle {
                                width: ieCol.width
                                height: 46 * hostWin.s
                                radius: 10 * hostWin.s
                                color: impFileMa.pressed ? "#1b3457" : "#132036"
                                border.color: "#1e304d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.4))

                                Row {
                                    anchors.fill: parent
                                    anchors.leftMargin: 12 * hostWin.s
                                    anchors.rightMargin: 12 * hostWin.s
                                    spacing: 8 * hostWin.s

                                    Column {
                                        width: parent.width - 74 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 1 * hostWin.s

                                        Text {
                                            width: parent.width
                                            text: modelData.name || ""
                                            textFormat: Text.PlainText
                                            color: "#e6f1ff"
                                            font.pixelSize: 12.5 * hostWin.s
                                            font.bold: true
                                            elide: Text.ElideRight
                                        }
                                        Text {
                                            width: parent.width
                                            text: (modelData.dir || "") + " • " + Math.max(1, Math.round((modelData.size || 0) / 1024)) + " KB"
                                            textFormat: Text.PlainText
                                            color: "#7f9bc2"
                                            font.pixelSize: 10 * hostWin.s
                                            elide: Text.ElideRight
                                        }
                                    }

                                    Text {
                                        width: 64 * hostWin.s
                                        anchors.verticalCenter: parent.verticalCenter
                                        horizontalAlignment: Text.AlignRight
                                        text: compositor.t("Importuj", "Import")
                                        color: "#00e5ff"
                                        font.pixelSize: 12 * hostWin.s
                                        font.bold: true
                                    }
                                }

                                MouseArea {
                                    id: impFileMa
                                    anchors.fill: parent
                                    onClicked: compositor.importBookmarksFile(modelData.path)
                                }
                            }
                        }
                    }
                }
            }

            // Floating quick toast feedback (e.g. "Link copied")
            Rectangle {
                z: 90
                visible: compositor.quickToastText.length > 0
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: bottomNavBar.visible ? bottomNavBar.top : parent.bottom
                anchors.bottomMargin: 16 * hostWin.s
                width: Math.min(parent.width - 28 * hostWin.s, quickToastLbl.implicitWidth + 32 * hostWin.s)
                height: 38 * hostWin.s
                radius: 19 * hostWin.s
                color: "#ee0f233b"
                border.color: "#00e5ff"
                border.width: Math.max(1, Math.round(hostWin.s * 0.6))

                Text {
                    id: quickToastLbl
                    anchors.centerIn: parent
                    text: compositor.quickToastText
                    textFormat: Text.PlainText
                    color: "#e8f6ff"
                    font.pixelSize: 13 * hostWin.s
                    font.bold: true
                }
            }

            // === Address & Search Input Overlay ===
            // Sits directly above the native Sailfish keyboard for one-handed URL entry and search queries.
            // 4. Thumb-First Address & Search Overlay (sits right above native Sailfish OS keyboard!)
            Rectangle {
                id: addressDock
                z: 60
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: hostWin.activeKeyboardHeight
                height: addrCol.implicitHeight + 22 * hostWin.s
                color: "#0e1729"
                visible: compositor.addressSheetOpen

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#00e5ff"
                }

                Column {
                    id: addrCol
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 11 * hostWin.s
                    spacing: 10 * hostWin.s

                    // One-tap quick bookmarks right above the address input
                    Flickable {
                        width: parent.width
                        height: 36 * hostWin.s
                        contentWidth: quickRow.implicitWidth
                        clip: true

                        Row {
                            id: quickRow
                            spacing: 8 * hostWin.s
                            Repeater {
                                model: compositor.savedBookmarks
                                delegate: Rectangle {
                                    height: 34 * hostWin.s
                                    width: qTxt.implicitWidth + 22 * hostWin.s
                                    radius: 17 * hostWin.s
                                    color: "#182945"
                                    Text {
                                        id: qTxt
                                        anchors.centerIn: parent
                                        text: modelData.title || compositor.displayHost(modelData.url)
                                        textFormat: Text.PlainText
                                        color: "#cfe4ff"
                                        font.pixelSize: 12 * hostWin.s
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.navigateTo(modelData.url)
                                    }
                                }
                            }
                        }
                    }

                    // Full-width thumb-friendly URL / search field (submitted via keyboard Enter key)
                    Rectangle {
                        width: parent.width
                        height: 48 * hostWin.s
                        radius: 24 * hostWin.s
                        color: "#172640"
                        border.color: "#00e5ff"
                        border.width: Math.max(2, Math.round(hostWin.s * 0.7))

                        TextInput {
                            id: urlInput
                            anchors.fill: parent
                            anchors.leftMargin: 16 * hostWin.s
                            anchors.rightMargin: 42 * hostWin.s
                            verticalAlignment: TextInput.AlignVCenter
                            color: "#ffffff"
                            selectionColor: "#00a6cc"
                            font.pixelSize: 15 * hostWin.s
                            inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhUrlCharactersOnly
                            clip: true
                            onAccepted: compositor.navigateTo(text)
                        }

                        // Long-press on address text in URL input -> Copy / Add to Bookmarks (Folder or Standalone)
                        MouseArea {
                            id: urlInputHoldArea
                            anchors.left: parent.left
                            anchors.right: clearUrlBtn.left
                            anchors.top: parent.top
                            anchors.bottom: parent.bottom
                            pressAndHoldInterval: 420
                            onClicked: {
                                compositor.urlReplaceOnNextType = false
                                urlInput.deselect()
                                urlInput.cursorPosition = urlInput.text.length
                                urlInput.forceActiveFocus()
                                compositor.showNativeIm("qml", "url", urlInput.text)
                            }
                            onPressAndHold: {
                                var targetUrl = urlInput.text.trim()
                                if (!targetUrl) targetUrl = compositor.currentUrl
                                compositor.openPageActionMenu(targetUrl, compositor.currentTitle, "")
                            }
                        }

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 16 * hostWin.s
                            anchors.verticalCenter: parent.verticalCenter
                            text: compositor.t("Wpisz adres lub szukaj...", "Enter URL or search...", "URL oder Suche eingeben...", "Saisir une URL ou rechercher...", "Escribe URL o busca...")
                            color: "#6f8ab0"
                            font.pixelSize: 14 * hostWin.s
                            visible: urlInput.text.length === 0
                        }

                        Rectangle {
                            id: clearUrlBtn
                            visible: urlInput.text.length > 0
                            anchors.right: parent.right
                            anchors.rightMargin: 8 * hostWin.s
                            anchors.verticalCenter: parent.verticalCenter
                            width: 28 * hostWin.s
                            height: 28 * hostWin.s
                            radius: 14 * hostWin.s
                            color: "#273d63"
                            Text {
                                anchors.centerIn: parent
                                text: "✕"
                                color: "#dceaff"
                                font.pixelSize: 12 * hostWin.s
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    compositor.urlReplaceOnNextType = false
                                    urlInput.text = ""
                                    urlInput.forceActiveFocus()
                                    compositor.showNativeIm("qml", "url", "")
                                }
                            }
                        }
                    }
                }
            }

            // === Web Input Toolbar & Contextual Action Pills ===
            // Provides the web-form Done/Enter bar plus one-tap pills for SMS OTP, detected calendar events, and updates.
            // 5. Live Web-Page Keyboard Toolbar (sits flush above native Sailfish OS keyboard!)
            Rectangle {
                id: webInputDock
                z: 60
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.bottomMargin: hostWin.activeKeyboardHeight
                height: 44 * hostWin.s
                color: "#0e1729"
                visible: compositor.webInputOpen

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(2, hostWin.s)
                    color: "#00e5ff"
                }

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 8 * hostWin.s
                    anchors.rightMargin: 8 * hostWin.s
                    anchors.topMargin: 5 * hostWin.s
                    anchors.bottomMargin: 5 * hostWin.s
                    spacing: 6 * hostWin.s

                    // Hide keyboard
                    Rectangle {
                        width: 40 * hostWin.s
                        height: parent.height
                        radius: 10 * hostWin.s
                        color: "#1b2b47"
                        Text {
                            anchors.centerIn: parent
                            text: "▾"
                            color: "#cfe4ff"
                            font.pixelSize: 18 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.closeAllOverlays()
                        }
                    }

                    // Active field indicator (live typing directly on page)
                    Text {
                        width: parent.width - 146 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: (compositor.activeFieldIsPassword ? "🔒 " : "⌨ ")
                              + (compositor.activeFieldPlaceholder.length > 0
                                 ? compositor.activeFieldPlaceholder
                                 : "Wpisywanie na żywo")
                        color: "#9db8de"
                        font.pixelSize: 13 * hostWin.s
                        elide: Text.ElideRight
                    }

                    // Jump to next input field (Tab)
                    Rectangle {
                        width: 44 * hostWin.s
                        height: parent.height
                        radius: 10 * hostWin.s
                        color: "#1b2b47"
                        Text {
                            anchors.centerIn: parent
                            text: "⇥"
                            color: "#cfe4ff"
                            font.pixelSize: 16 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.bridgeRequest("POST", "/key", { "key": "Tab" }, null)
                        }
                    }

                    // Submit / Enter
                    Rectangle {
                        width: 44 * hostWin.s
                        height: parent.height
                        radius: 10 * hostWin.s
                        color: "#00c8e8"
                        Text {
                            anchors.centerIn: parent
                            text: "↵"
                            color: "#06111f"
                            font.pixelSize: 17 * hostWin.s
                            font.bold: true
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                if (touchKeyboardLoader.item) {
                                    touchKeyboardLoader.item.doSubmit()
                                } else {
                                    compositor.submitWebInput()
                                }
                            }
                        }
                    }
                }
            }

            // 5b. Hardened One-Tap SMS OTP Autofill Pill (from FishMessage, strict 4-8 ASCII digits)
            Rectangle {
                id: otpBanner
                z: 75
                visible: compositor.pendingOtpCode.length >= 4 && !compositor.addressSheetOpen && !compositor.drawerOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 10 * hostWin.s
                anchors.rightMargin: 10 * hostWin.s
                anchors.bottom: compositor.webInputOpen
                                ? webInputDock.top
                                : (bottomNavBar.visible ? bottomNavBar.top : parent.bottom)
                anchors.bottomMargin: 8 * hostWin.s
                height: 46 * hostWin.s
                radius: 23 * hostWin.s
                color: "#0e2238"
                border.color: "#00e5ff"
                border.width: Math.max(2, Math.round(hostWin.s * 0.7))

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 14 * hostWin.s
                    anchors.rightMargin: 6 * hostWin.s
                    spacing: 8 * hostWin.s

                    Text {
                        width: parent.width - 42 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: "🔐 Wklej kod " + compositor.pendingOtpCode
                              + (compositor.pendingOtpSender.length > 0 ? (" (" + compositor.pendingOtpSender + ")") : "")
                        textFormat: Text.PlainText
                        color: "#00e5ff"
                        font.pixelSize: 14 * hostWin.s
                        font.bold: true
                        elide: Text.ElideRight

                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.consumePendingOtp()
                        }
                    }

                    Rectangle {
                        width: 32 * hostWin.s
                        height: 32 * hostWin.s
                        radius: 16 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        color: "#1b3352"
                        Text {
                            anchors.centerIn: parent
                            text: "✕"
                            color: "#cfe4ff"
                            font.pixelSize: 13 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.dismissPendingOtp()
                        }
                    }
                }
            }

            // 5c. One-Tap Tech-Calendar Event Pill (detected JSON-LD Event / Google Calendar / .ics)
            Rectangle {
                id: calendarBanner
                z: 74
                visible: compositor.pendingCalTitle.length > 0
                         && compositor.pendingOtpCode.length < 4
                         && !compositor.addressSheetOpen
                         && !compositor.drawerOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 10 * hostWin.s
                anchors.rightMargin: 10 * hostWin.s
                anchors.bottom: compositor.webInputOpen
                                ? webInputDock.top
                                : (bottomNavBar.visible ? bottomNavBar.top : parent.bottom)
                anchors.bottomMargin: 8 * hostWin.s
                height: 46 * hostWin.s
                radius: 23 * hostWin.s
                color: "#0d2923"
                border.color: "#2ee59d"
                border.width: Math.max(2, Math.round(hostWin.s * 0.7))

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 14 * hostWin.s
                    anchors.rightMargin: 6 * hostWin.s
                    spacing: 8 * hostWin.s

                    Text {
                        width: parent.width - 42 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: "📅 Tech-Calendar: " + compositor.pendingCalTitle
                              + (compositor.pendingCalSub.length > 0 ? (" (" + compositor.pendingCalSub + ")") : "")
                        textFormat: Text.PlainText
                        color: "#2ee59d"
                        font.pixelSize: 13 * hostWin.s
                        font.bold: true
                        elide: Text.ElideRight

                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.sendDetectedCalendarEvent()
                        }
                    }

                    Rectangle {
                        width: 32 * hostWin.s
                        height: 32 * hostWin.s
                        radius: 16 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        color: "#164037"
                        Text {
                            anchors.centerIn: parent
                            text: "✕"
                            color: "#c8f7e4"
                            font.pixelSize: 13 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.dismissPendingCalendar()
                        }
                    }
                }
            }

            // 5d. One-Tap App Update Pill (opens Tech-Web UpdatePage directly, hidden in Child mode)
            Rectangle {
                id: updateBanner
                z: 73
                visible: !compositor.isChildProfile
                         && compositor.updateAvailable
                         && !compositor.updateBannerDismissed
                         && compositor.updateLatestVersion.length > 0
                         && compositor.pendingOtpCode.length < 4
                         && compositor.pendingCalTitle.length === 0
                         && !compositor.addressSheetOpen
                         && !compositor.drawerOpen
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: 10 * hostWin.s
                anchors.rightMargin: 10 * hostWin.s
                anchors.bottom: compositor.webInputOpen
                                ? webInputDock.top
                                : (bottomNavBar.visible ? bottomNavBar.top : parent.bottom)
                anchors.bottomMargin: 8 * hostWin.s
                height: 44 * hostWin.s
                radius: 22 * hostWin.s
                color: "#0d2238"
                border.color: "#00e5ff"
                border.width: Math.max(2, Math.round(hostWin.s * 0.65))

                Row {
                    anchors.fill: parent
                    anchors.leftMargin: 14 * hostWin.s
                    anchors.rightMargin: 6 * hostWin.s
                    spacing: 8 * hostWin.s

                    Text {
                        width: parent.width - 42 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: "⬆ Dostępna aktualizacja Tech-Web v" + compositor.updateLatestVersion
                        textFormat: Text.PlainText
                        color: "#00e5ff"
                        font.pixelSize: 13 * hostWin.s
                        font.bold: true
                        elide: Text.ElideRight

                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.openUpdatesPage()
                        }
                    }

                    Rectangle {
                        width: 30 * hostWin.s
                        height: 30 * hostWin.s
                        radius: 15 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        color: "#1b3352"
                        Text {
                            anchors.centerIn: parent
                            text: "✕"
                            color: "#cfe4ff"
                            font.pixelSize: 12 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.updateBannerDismissed = true
                        }
                    }
                }
            }

            // === Bottom Thumb Navigation Bar & Gesture Feedback ===
            // Renders swipe-enabled back/forward/tabs controls, URL pill, and WebApp collapse/restore button.
            // 6. Gesture Feedback Pill (shown while swiping on bottom bar)
            Rectangle {
                id: gestureHud
                z: 80
                visible: compositor.gesturePreview.length > 0 && !compositor.addressSheetOpen && !compositor.webInputOpen
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: bottomNavBar.top
                anchors.bottomMargin: 12 * hostWin.s
                width: gestureHudLabel.implicitWidth + 32 * hostWin.s
                height: 38 * hostWin.s
                radius: 19 * hostWin.s
                color: "#e60e1c33"
                border.color: "#00e5ff"
                border.width: Math.max(2, Math.round(hostWin.s * 0.6))

                Text {
                    id: gestureHudLabel
                    anchors.centerIn: parent
                    text: compositor.gesturePreview === "back"
                          ? compositor.t("‹  Wstecz", "‹  Back", "‹  Zurück", "‹  Précédent", "‹  Atrás")
                          : (compositor.gesturePreview === "forward"
                             ? compositor.t("Dalej  ›", "Forward  ›", "Vorwärts  ›", "Suivant  ›", "Adelante  ›")
                             : compositor.t("▲  Karty i zakładki", "▲  Tabs & bookmarks", "▲  Tabs & Lesezeichen", "▲  Onglets & favoris", "▲  Pestañas y marcadores"))
                    color: "#e8f6ff"
                    font.pixelSize: 14 * hostWin.s
                    font.bold: true
                }
            }

            // 6b. Bottom Thumb Navigation Bar (Gesture-first: swipe bar for Back/Forward/Tabs)
            Rectangle {
                id: bottomNavBar
                z: 30
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: hostWin.navBarHeight
                visible: height > 0 && !compositor.addressSheetOpen && !compositor.webInputOpen
                color: "#0c1322"

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(1, Math.round(hostWin.s * 0.5))
                    color: "#1e304d"
                }

                // Subtle gesture-swipe handle cue at top center of bar
                Rectangle {
                    anchors.top: parent.top
                    anchors.topMargin: Math.max(3, Math.round(hostWin.s * 1.5))
                    anchors.horizontalCenter: parent.horizontalCenter
                    width: 28 * hostWin.s
                    height: Math.max(2, Math.round(hostWin.s * 1.0))
                    radius: height / 2
                    color: "#334d75"
                }

                // Gesture-First Browser & Shared WebApp Thumb Bar (no < > arrows)
                Row {
                    visible: !compositor.isWebApp
                    anchors.fill: parent
                    anchors.leftMargin: 10 * hostWin.s
                    anchors.rightMargin: 6 * hostWin.s
                    spacing: 6 * hostWin.s

                    // Wide Tappable & Swipeable URL Pill (right = Back, left = Forward, up = Tabs/Bookmarks)
                    Rectangle {
                        id: urlBarPill
                        width: parent.width - 96 * hostWin.s
                        height: 40 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        radius: 20 * hostWin.s
                        color: compositor.gesturePreview.length > 0 ? "#1b3154" : "#16243d"
                        border.color: compositor.gesturePreview.length > 0
                                      ? "#00e5ff"
                                      : (compositor.isChildProfile ? "#2ee59d" : "#243b61")
                        border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: 14 * hostWin.s
                            anchors.rightMargin: 14 * hostWin.s
                            spacing: 6 * hostWin.s

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.isChildProfile ? "🛡" : (compositor.currentUrl.indexOf("https://") === 0 ? "🔒" : "🌐")
                                font.pixelSize: 12 * hostWin.s
                            }

                            Text {
                                width: parent.width - 22 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.displayHost(compositor.currentUrl)
                                textFormat: Text.PlainText
                                color: "#e8f2ff"
                                font.pixelSize: 14 * hostWin.s
                                elide: Text.ElideRight
                            }
                        }

                        MouseArea {
                            id: urlGestureArea
                            anchors.fill: parent
                            property real startX: 0
                            property real startY: 0
                            property bool dragged: false
                            property bool longPressed: false

                            Timer {
                                id: urlLongPressTimer
                                interval: 420
                                repeat: false
                                onTriggered: {
                                    if (!urlGestureArea.pressed || urlGestureArea.dragged) return
                                    urlGestureArea.longPressed = true
                                    compositor.gesturePreview = ""
                                    compositor.openPageActionMenu(compositor.currentUrl, compositor.currentTitle, "")
                                }
                            }

                            onPressed: {
                                startX = mouse.x
                                startY = mouse.y
                                dragged = false
                                longPressed = false
                                compositor.gesturePreview = ""
                                urlLongPressTimer.restart()
                            }

                            onPositionChanged: {
                                var dx = mouse.x - startX
                                var dy = mouse.y - startY
                                var thresh = 26 * hostWin.s
                                if (Math.abs(dx) > 18 * hostWin.s || Math.abs(dy) > 18 * hostWin.s) {
                                    dragged = true
                                    urlLongPressTimer.stop()
                                }
                                if (longPressed) return
                                if (dy < -thresh && Math.abs(dy) > Math.abs(dx) * 1.15) {
                                    compositor.gesturePreview = "drawer"
                                } else if (dx > thresh && Math.abs(dx) > Math.abs(dy) * 1.15) {
                                    compositor.gesturePreview = "back"
                                } else if (dx < -thresh && Math.abs(dx) > Math.abs(dy) * 1.15) {
                                    compositor.gesturePreview = "forward"
                                } else {
                                    compositor.gesturePreview = ""
                                }
                            }

                            onReleased: {
                                urlLongPressTimer.stop()
                                if (longPressed) {
                                    longPressed = false
                                    return
                                }
                                var act = compositor.gesturePreview
                                compositor.gesturePreview = ""
                                if (act === "back") {
                                    compositor.drawerOpen = false
                                    compositor.quickMenuOpen = false
                                    compositor.bridgeRequest("POST", "/back", {}, function() { compositor.pollState() })
                                } else if (act === "forward") {
                                    compositor.drawerOpen = false
                                    compositor.quickMenuOpen = false
                                    compositor.bridgeRequest("POST", "/forward", {}, function() { compositor.pollState() })
                                } else if (act === "drawer") {
                                    compositor.quickMenuOpen = false
                                    compositor.historySheetOpen = false
                                    compositor.importExportSheetOpen = false
                                    compositor.pollState()
                                    compositor.drawerOpen = !compositor.drawerOpen
                                } else if (!dragged) {
                                    compositor.drawerOpen = false
                                    compositor.quickMenuOpen = false
                                    compositor.historySheetOpen = false
                                    compositor.importExportSheetOpen = false
                                    compositor.webInputOpen = false
                                    urlInput.text = compositor.currentUrl
                                    compositor.urlReplaceOnNextType = true
                                    compositor.addressSheetOpen = true
                                    urlInput.forceActiveFocus()
                                    urlInput.selectAll()
                                }
                            }

                            onCanceled: {
                                urlLongPressTimer.stop()
                                longPressed = false
                                compositor.gesturePreview = ""
                            }
                        }
                    }

                    // 3-Dots Quick Menu button (Historia, Zakładki, Hasła, Import/Eksport)
                    // Long-press still provides direct manual keyboard trigger when needed.
                    Rectangle {
                        id: quickMenuBtn
                        width: 42 * hostWin.s
                        height: parent.height
                        color: "transparent"

                        Rectangle {
                            anchors.centerIn: parent
                            width: 26 * hostWin.s
                            height: 26 * hostWin.s
                            radius: 6 * hostWin.s
                            color: compositor.quickMenuOpen
                                   ? "#2200e5ff"
                                   : (quickMenuMa.pressed ? "#1800e5ff" : "transparent")
                            border.color: compositor.quickMenuOpen ? "#7a00e5ff" : "transparent"
                            border.width: Math.max(1, Math.round(hostWin.s * 0.55))

                            Column {
                                anchors.centerIn: parent
                                spacing: 3.5 * hostWin.s

                                Repeater {
                                    model: 3
                                    delegate: Rectangle {
                                        width: 4 * hostWin.s
                                        height: 4 * hostWin.s
                                        radius: 2 * hostWin.s
                                        color: "#00e5ff"
                                    }
                                }
                            }
                        }

                        MouseArea {
                            id: quickMenuMa
                            anchors.fill: parent
                            onClicked: compositor.toggleQuickMenu()
                            onPressAndHold: {
                                compositor.closeAllOverlays()
                                compositor.webInputOpen = true
                            }
                        }
                    }

                    // Tabs & Drawer menu
                    Rectangle {
                        width: 42 * hostWin.s
                        height: parent.height
                        color: "transparent"

                        Rectangle {
                            anchors.centerIn: parent
                            width: 26 * hostWin.s
                            height: 26 * hostWin.s
                            radius: 6 * hostWin.s
                            color: compositor.drawerOpen ? "#00e5ff" : "transparent"
                            border.color: "#cfe4ff"
                            border.width: Math.max(2, Math.round(hostWin.s * 0.6))

                            Text {
                                anchors.centerIn: parent
                                text: compositor.openTabs.length > 0 ? String(compositor.openTabs.length) : "☰"
                                color: compositor.drawerOpen ? "#09101d" : "#e6f1ff"
                                font.pixelSize: 12 * hostWin.s
                                font.bold: true
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                compositor.quickMenuOpen = false
                                compositor.historySheetOpen = false
                                compositor.importExportSheetOpen = false
                                compositor.pollState()
                                compositor.drawerOpen = !compositor.drawerOpen
                            }
                        }
                    }
                }

                // Slim WebApp Mode Bar (YouTube Music etc.)
                Row {
                    visible: compositor.isWebApp && !compositor.webAppBarCollapsed
                    anchors.fill: parent
                    anchors.leftMargin: 10 * hostWin.s
                    anchors.rightMargin: 10 * hostWin.s
                    spacing: 8 * hostWin.s

                    Rectangle {
                        width: 44 * hostWin.s
                        height: parent.height
                        color: "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "‹"
                            color: "#e6f1ff"
                            font.pixelSize: 24 * hostWin.s
                            font.bold: true
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.bridgeRequest("POST", "/back", {}, null)
                        }
                    }

                    Text {
                        width: parent.width - 176 * hostWin.s
                        anchors.verticalCenter: parent.verticalCenter
                        text: compositor.initialTitle
                        color: "#9db6d9"
                        font.pixelSize: 13 * hostWin.s
                        font.bold: true
                        elide: Text.ElideRight
                    }

                    Rectangle {
                        width: 40 * hostWin.s
                        height: parent.height
                        color: "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "⌨"
                            color: "#00e5ff"
                            font.pixelSize: 18 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                compositor.webInputOpen = true
                            }
                        }
                    }

                    Rectangle {
                        width: 40 * hostWin.s
                        height: parent.height
                        color: "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "↻"
                            color: "#cfe4ff"
                            font.pixelSize: 18 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.bridgeRequest("POST", "/reload", {}, null)
                        }
                    }

                    Rectangle {
                        width: 36 * hostWin.s
                        height: parent.height
                        color: "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "▾"
                            color: "#7f9bc2"
                            font.pixelSize: 18 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: compositor.webAppBarCollapsed = true
                        }
                    }
                }
            }

            // Floating restore pill when WebApp bar is collapsed (100% fullscreen WebApp!)
            Rectangle {
                z: 35
                visible: compositor.isWebApp && compositor.webAppBarCollapsed && !compositor.webInputOpen
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: 10 * hostWin.s
                width: 36 * hostWin.s
                height: 28 * hostWin.s
                radius: 14 * hostWin.s
                color: "#aa0c1322"
                border.color: "#4400e5ff"
                border.width: Math.max(1, Math.round(hostWin.s * 0.4))
                Text {
                    anchors.centerIn: parent
                    text: "▲"
                    color: "#00e5ff"
                    font.pixelSize: 11 * hostWin.s
                }
                MouseArea {
                    anchors.fill: parent
                    onClicked: compositor.webAppBarCollapsed = false
                }
            }

            // === Fallback Pure-QML Touch Keyboard ===
            // Lazily instantiated only when Sailfish OS's native Maliit keyboard service is unavailable.
            // 7. Fallback Pure-QML Touch Keyboard (ONLY loaded if native Sailfish OS Maliit IM is unavailable)
            Loader {
                id: touchKeyboardLoader
                z: 100
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: active ? Math.round(236 * hostWin.s) : 0
                active: !compositor.nativeImAvailable && (compositor.addressSheetOpen || compositor.webInputOpen || (compositor.bookmarksSheetOpen && compositor.bmInputTarget.length > 0))
                sourceComponent: touchKeyboardComponent
            }

            Component {
                id: touchKeyboardComponent
                Rectangle {
                    id: touchKeyboard
                    anchors.fill: parent
                    color: "#0a111f"

                property string kbMode: "abc" // "abc", "sym"
                property bool shiftOn: false
                property var polishMap: ({
                    "a": ["ą"],
                    "c": ["ć"],
                    "e": ["ę"],
                    "l": ["ł"],
                    "n": ["ń"],
                    "o": ["ó"],
                    "s": ["ś"],
                    "z": ["ż", "ź"]
                })
                property bool accentPickerVisible: false
                property var accentChoices: []
                property real accentAnchorX: 0
                property real accentAnchorY: 0
                property string previewChar: ""
                property real previewX: 0
                property real previewY: 0

                function typeChar(ch) {
                    var out = shiftOn ? ch.toUpperCase() : ch
                    if (shiftOn) shiftOn = false
                    if (compositor.bookmarksSheetOpen && compositor.bmInputTarget.length > 0) {
                        if (compositor.bmInputTarget === "folderName") {
                            compositor.bmFolderNameInput = compositor.bmFolderNameInput + out
                        } else if (compositor.bmInputTarget === "pageTitle") {
                            compositor.bmPageTitleInput = compositor.bmPageTitleInput + out
                        } else if (compositor.bmInputTarget === "pageUrl") {
                            compositor.bmPageUrlInput = compositor.bmPageUrlInput + out
                        }
                    } else if (compositor.addressSheetOpen) {
                        urlInput.text = urlInput.text + out
                    } else if (compositor.webInputOpen) {
                        compositor.bridgeRequest("POST", "/text", { "text": out, "enter": false }, null)
                    }
                }

                function doBackspace() {
                    if (compositor.bookmarksSheetOpen && compositor.bmInputTarget.length > 0) {
                        if (compositor.bmInputTarget === "folderName" && compositor.bmFolderNameInput.length > 0) {
                            compositor.bmFolderNameInput = compositor.bmFolderNameInput.slice(0, -1)
                        } else if (compositor.bmInputTarget === "pageTitle" && compositor.bmPageTitleInput.length > 0) {
                            compositor.bmPageTitleInput = compositor.bmPageTitleInput.slice(0, -1)
                        } else if (compositor.bmInputTarget === "pageUrl" && compositor.bmPageUrlInput.length > 0) {
                            compositor.bmPageUrlInput = compositor.bmPageUrlInput.slice(0, -1)
                        }
                    } else if (compositor.addressSheetOpen) {
                        if (urlInput.text.length > 0) {
                            urlInput.text = urlInput.text.slice(0, urlInput.text.length - 1)
                        }
                    } else if (compositor.webInputOpen) {
                        compositor.bridgeRequest("POST", "/key", { "key": "Backspace" }, null)
                    }
                }

                function doSubmit() {
                    accentPickerVisible = false
                    if (compositor.bookmarksSheetOpen && compositor.bmInputTarget.length > 0) {
                        if (compositor.bmFormMode === "add_page" && compositor.bmInputTarget === "pageTitle" && compositor.bmPageUrlInput.trim().length === 0) {
                            compositor.bmInputTarget = "pageUrl"
                        } else {
                            compositor.submitBookmarkForm()
                        }
                    } else if (compositor.addressSheetOpen) {
                        compositor.navigateTo(urlInput.text)
                    } else if (compositor.webInputOpen) {
                        compositor.submitWebInput()
                    }
                }

                function showPreview(ch, item) {
                    var pt = item.mapToItem(touchKeyboard, item.width / 2, 0)
                    previewX = Math.max(24 * hostWin.s, Math.min(touchKeyboard.width - 24 * hostWin.s, pt.x))
                    previewY = pt.y - 54 * hostWin.s
                    previewChar = ch
                }

                function hidePreview() {
                    previewChar = ""
                }

                function openAccentPicker(choices, item) {
                    var pt = item.mapToItem(touchKeyboard, item.width / 2, 0)
                    accentChoices = choices
                    accentAnchorX = pt.x
                    accentAnchorY = pt.y - 58 * hostWin.s
                    accentPickerVisible = true
                }

                Component {
                    id: alphaKeyDelegate
                    Rectangle {
                        id: keyRect
                        property string baseChar: parent ? parent.keyChar : ""
                        property var plVariants: (touchKeyboard.kbMode === "abc" && touchKeyboard.polishMap[baseChar]) ? touchKeyboard.polishMap[baseChar] : null
                        property bool longTriggered: false

                        anchors.fill: parent
                        radius: 8 * hostWin.s
                        color: keyMa.pressed ? "#00c8e8" : "#182640"

                        Text {
                            anchors.centerIn: parent
                            text: touchKeyboard.shiftOn ? keyRect.baseChar.toUpperCase() : keyRect.baseChar
                            color: keyMa.pressed ? "#06111f" : "#eef5ff"
                            font.pixelSize: 17 * hostWin.s
                            font.bold: true
                        }

                        // Subtle Polish diacritic hint in top-right corner
                        Text {
                            visible: keyRect.plVariants !== null
                            anchors.top: parent.top
                            anchors.right: parent.right
                            anchors.topMargin: 2 * hostWin.s
                            anchors.rightMargin: 3 * hostWin.s
                            text: keyRect.plVariants ? (touchKeyboard.shiftOn ? keyRect.plVariants[0].toUpperCase() : keyRect.plVariants[0]) : ""
                            color: keyMa.pressed ? "#06111f" : "#5d84b3"
                            font.pixelSize: 9 * hostWin.s
                        }

                        Timer {
                            id: lpTimer
                            interval: 280
                            repeat: false
                            onTriggered: {
                                if (!keyMa.pressed || !keyRect.plVariants) return
                                keyRect.longTriggered = true
                                if (keyRect.plVariants.length === 1) {
                                    var accent = keyRect.plVariants[0]
                                    touchKeyboard.showPreview(touchKeyboard.shiftOn ? accent.toUpperCase() : accent, keyRect)
                                    touchKeyboard.typeChar(accent)
                                } else {
                                    touchKeyboard.hidePreview()
                                    touchKeyboard.openAccentPicker(keyRect.plVariants, keyRect)
                                }
                            }
                        }

                        MouseArea {
                            id: keyMa
                            anchors.fill: parent
                            onPressed: {
                                touchKeyboard.accentPickerVisible = false
                                keyRect.longTriggered = false
                                touchKeyboard.showPreview(touchKeyboard.shiftOn ? keyRect.baseChar.toUpperCase() : keyRect.baseChar, keyRect)
                                if (keyRect.plVariants) lpTimer.start()
                            }
                            onReleased: {
                                lpTimer.stop()
                                touchKeyboard.hidePreview()
                                if (!keyRect.longTriggered) {
                                    touchKeyboard.typeChar(keyRect.baseChar)
                                }
                            }
                            onCanceled: {
                                lpTimer.stop()
                                touchKeyboard.hidePreview()
                            }
                        }
                    }
                }

                Rectangle {
                    anchors.top: parent.top
                    anchors.left: parent.left
                    anchors.right: parent.right
                    height: Math.max(1, Math.round(hostWin.s * 0.5))
                    color: "#1f3252"
                }

                Column {
                    anchors.fill: parent
                    anchors.margins: 6 * hostWin.s
                    spacing: 6 * hostWin.s

                    // Row 1
                    Row {
                        id: kbRow1
                        width: parent.width
                        height: 50 * hostWin.s
                        spacing: 4 * hostWin.s
                        Repeater {
                            model: touchKeyboard.kbMode === "sym"
                                   ? ["1","2","3","4","5","6","7","8","9","0"]
                                   : ["q","w","e","r","t","y","u","i","o","p"]
                            delegate: Loader {
                                property string keyChar: modelData
                                width: (kbRow1.width - 36 * hostWin.s) / 10
                                height: kbRow1.height
                                sourceComponent: alphaKeyDelegate
                            }
                        }
                    }

                    // Row 2
                    Row {
                        id: kbRow2
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: parent.width * 0.94
                        height: 50 * hostWin.s
                        spacing: 4 * hostWin.s
                        Repeater {
                            model: touchKeyboard.kbMode === "sym"
                                   ? ["@","#","$","%","&","-","_","/","?"]
                                   : ["a","s","d","f","g","h","j","k","l"]
                            delegate: Loader {
                                property string keyChar: modelData
                                width: (kbRow2.width - 32 * hostWin.s) / 9
                                height: kbRow2.height
                                sourceComponent: alphaKeyDelegate
                            }
                        }
                    }

                    // Row 3 (Shift + 7 keys + Backspace)
                    Row {
                        id: kbRow3
                        width: parent.width
                        height: 50 * hostWin.s
                        spacing: 4 * hostWin.s

                        Rectangle {
                            width: 48 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: touchKeyboard.shiftOn ? "#00c8e8" : "#1f3252"
                            Text {
                                anchors.centerIn: parent
                                text: "⇧"
                                color: touchKeyboard.shiftOn ? "#06111f" : "#dceaff"
                                font.pixelSize: 18 * hostWin.s
                                font.bold: true
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: touchKeyboard.shiftOn = !touchKeyboard.shiftOn
                            }
                        }

                        Repeater {
                            model: touchKeyboard.kbMode === "sym"
                                   ? [":",";","!","(",")","=","+"]
                                   : ["z","x","c","v","b","n","m"]
                            delegate: Loader {
                                property string keyChar: modelData
                                width: (kbRow3.width - 132 * hostWin.s) / 7
                                height: kbRow3.height
                                sourceComponent: alphaKeyDelegate
                            }
                        }

                        Rectangle {
                            width: 52 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: bsMa.pressed ? "#ff5277" : "#243657"
                            Text {
                                anchors.centerIn: parent
                                text: "⌫"
                                color: "#eef5ff"
                                font.pixelSize: 17 * hostWin.s
                            }
                            MouseArea {
                                id: bsMa
                                anchors.fill: parent
                                onClicked: touchKeyboard.doBackspace()
                                onPressAndHold: {
                                    if (compositor.addressSheetOpen) {
                                        urlInput.text = ""
                                    } else if (compositor.webInputOpen) {
                                        compositor.bridgeRequest("POST", "/key", { "key": "Backspace" }, null)
                                    }
                                }
                            }
                        }
                    }

                    // Row 4 (123 | . | wide Space | .pl / / | Enter)
                    Row {
                        width: parent.width
                        height: 50 * hostWin.s
                        spacing: 4 * hostWin.s

                        Rectangle {
                            width: 56 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: touchKeyboard.kbMode === "sym" ? "#00c8e8" : "#1f3252"
                            Text {
                                anchors.centerIn: parent
                                text: touchKeyboard.kbMode === "sym" ? "ABC" : "123"
                                color: touchKeyboard.kbMode === "sym" ? "#06111f" : "#dceaff"
                                font.pixelSize: 13 * hostWin.s
                                font.bold: true
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: {
                                    touchKeyboard.accentPickerVisible = false
                                    touchKeyboard.kbMode = (touchKeyboard.kbMode === "sym" ? "abc" : "sym")
                                }
                            }
                        }

                        Rectangle {
                            width: 38 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: dotMa.pressed ? "#00c8e8" : "#182640"
                            Text {
                                anchors.centerIn: parent
                                text: "."
                                color: "#eef5ff"
                                font.pixelSize: 18 * hostWin.s
                                font.bold: true
                            }
                            MouseArea {
                                id: dotMa
                                anchors.fill: parent
                                onClicked: touchKeyboard.typeChar(".")
                            }
                        }

                        Rectangle {
                            width: parent.width - 216 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: spMa.pressed ? "#00c8e8" : "#182640"
                            Text {
                                anchors.centerIn: parent
                                text: "spacja"
                                color: "#8ba3c7"
                                font.pixelSize: 13 * hostWin.s
                            }
                            MouseArea {
                                id: spMa
                                anchors.fill: parent
                                onClicked: touchKeyboard.typeChar(" ")
                            }
                        }

                        Rectangle {
                            id: tldKey
                            width: 48 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: tldMa.pressed ? "#00c8e8" : "#1b2e4d"

                            Text {
                                anchors.centerIn: parent
                                text: compositor.addressSheetOpen ? ".pl" : "@"
                                color: tldMa.pressed ? "#06111f" : "#00e5ff"
                                font.pixelSize: 14 * hostWin.s
                                font.bold: true
                            }

                            // Subtle corner dot hinting long-press TLD choices (.com, .eu, .org, .net)
                            Rectangle {
                                visible: compositor.addressSheetOpen
                                anchors.top: parent.top
                                anchors.right: parent.right
                                anchors.margins: 4 * hostWin.s
                                width: Math.max(3, Math.round(hostWin.s * 1.4))
                                height: width
                                radius: width / 2
                                color: tldMa.pressed ? "#06111f" : "#67d7ff"
                            }

                            Timer {
                                id: tldHoldTimer
                                interval: 280
                                repeat: false
                                onTriggered: {
                                    if (compositor.addressSheetOpen && tldMa.pressed) {
                                        tldMa.longPressed = true
                                        var pt = tldKey.mapToItem(touchKeyboard, tldKey.width / 2, 0)
                                        touchKeyboard.accentChoices = [".com", ".eu", ".org", ".net"]
                                        touchKeyboard.accentAnchorX = pt.x
                                        touchKeyboard.accentAnchorY = Math.max(4 * hostWin.s, pt.y - 58 * hostWin.s)
                                        touchKeyboard.accentPickerVisible = true
                                    }
                                }
                            }

                            MouseArea {
                                id: tldMa
                                anchors.fill: parent
                                property bool longPressed: false
                                onPressed: {
                                    longPressed = false
                                    touchKeyboard.accentPickerVisible = false
                                    if (compositor.addressSheetOpen) tldHoldTimer.restart()
                                }
                                onReleased: {
                                    tldHoldTimer.stop()
                                    if (!longPressed) {
                                        touchKeyboard.typeChar(compositor.addressSheetOpen ? ".pl" : "@")
                                    }
                                }
                                onCanceled: tldHoldTimer.stop()
                            }
                        }

                        // Graphical Enter keycap (↵) — submits URL/search or form Enter
                        Rectangle {
                            width: 58 * hostWin.s
                            height: parent.height
                            radius: 8 * hostWin.s
                            color: enterKeyMa.pressed ? "#3ae6ff" : "#00c8e8"

                            Item {
                                anchors.centerIn: parent
                                width: 24 * hostWin.s
                                height: 16 * hostWin.s

                                // Right vertical stem of Enter arrow
                                Rectangle {
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    width: Math.max(2, Math.round(hostWin.s * 2.2))
                                    height: 11 * hostWin.s
                                    radius: hostWin.s * 0.6
                                    color: "#06111f"
                                }

                                // Horizontal shaft pointing left
                                Rectangle {
                                    anchors.right: parent.right
                                    anchors.top: parent.top
                                    anchors.topMargin: 9 * hostWin.s
                                    width: 19 * hostWin.s
                                    height: Math.max(2, Math.round(hostWin.s * 2.2))
                                    radius: hostWin.s * 0.6
                                    color: "#06111f"
                                }

                                // Crisp left arrowhead
                                Text {
                                    anchors.left: parent.left
                                    anchors.leftMargin: -1 * hostWin.s
                                    anchors.verticalCenter: parent.top
                                    anchors.verticalCenterOffset: 10 * hostWin.s
                                    text: "◀"
                                    color: "#06111f"
                                    font.pixelSize: 11 * hostWin.s
                                    font.bold: true
                                }
                            }

                            MouseArea {
                                id: enterKeyMa
                                anchors.fill: parent
                                onClicked: touchKeyboard.doSubmit()
                            }
                        }
                    }
                }

                // Floating Key-Press Preview Bubble
                Rectangle {
                    visible: touchKeyboard.previewChar.length > 0 && !touchKeyboard.accentPickerVisible
                    x: touchKeyboard.previewX - width / 2
                    y: touchKeyboard.previewY
                    width: 46 * hostWin.s
                    height: 50 * hostWin.s
                    radius: 10 * hostWin.s
                    color: "#00c8e8"
                    border.color: "#ffffff"
                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))
                    z: 120
                    Text {
                        anchors.centerIn: parent
                        text: touchKeyboard.previewChar
                        color: "#06111f"
                        font.pixelSize: 22 * hostWin.s
                        font.bold: true
                    }
                }

                // Floating Multi-Choice Polish Accent Picker (e.g. z -> [ ż | ź ])
                Rectangle {
                    id: accentPicker
                    visible: touchKeyboard.accentPickerVisible
                    z: 130
                    width: accentRow.implicitWidth + 12 * hostWin.s
                    height: 54 * hostWin.s
                    x: Math.max(8 * hostWin.s, Math.min(touchKeyboard.width - width - 8 * hostWin.s, touchKeyboard.accentAnchorX - width / 2))
                    y: touchKeyboard.accentAnchorY
                    radius: 12 * hostWin.s
                    color: "#13233d"
                    border.color: "#00e5ff"
                    border.width: Math.max(2, Math.round(hostWin.s * 0.6))

                    Row {
                        id: accentRow
                        anchors.centerIn: parent
                        spacing: 6 * hostWin.s
                        Repeater {
                            model: touchKeyboard.accentChoices
                            delegate: Rectangle {
                                width: Math.max(46 * hostWin.s, accTxt.implicitWidth + 18 * hostWin.s)
                                height: 42 * hostWin.s
                                radius: 9 * hostWin.s
                                color: accMa.pressed ? "#00c8e8" : "#1f3559"
                                Text {
                                    id: accTxt
                                    anchors.centerIn: parent
                                    text: (touchKeyboard.shiftOn && modelData.length === 1) ? modelData.toUpperCase() : modelData
                                    color: accMa.pressed ? "#06111f" : "#ffffff"
                                    font.pixelSize: (modelData.length > 1 ? 14 : 20) * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    id: accMa
                                    anchors.fill: parent
                                    onClicked: {
                                        touchKeyboard.typeChar(modelData)
                                        touchKeyboard.accentPickerVisible = false
                                    }
                                }
                            }
                        }
                    }
                }
                }
            }
        }
    }

    // === Wayland Toplevel & Popup Surface Components ===
    // Instantiates Chromium XdgShell surfaces, fixes subsurface scaling, and routes pointer events to popups.
    Component {
        id: chromeComponent

        ShellSurfaceItem {
            id: shellItem
            property var toplevelObj: null
            property bool hasBubbleSubsurface: false
            readonly property real surfW: (surface && surface.destinationSize && surface.destinationSize.width > 0)
                ? surface.destinationSize.width
                : ((surface && surface.bufferSize.width > 0)
                    ? (surface.bufferSize.width / Math.max(1, surface.bufferScale))
                    : 0)
            readonly property real surfH: (surface && surface.destinationSize && surface.destinationSize.height > 0)
                ? surface.destinationSize.height
                : ((surface && surface.bufferSize.height > 0)
                    ? (surface.bufferSize.height / Math.max(1, surface.bufferScale))
                    : 0)
            x: 0
            y: 0
            width: surfW >= 320 ? surfW : hostWin.baseLogicalW
            height: surfH >= 240 ? surfH : hostWin.baseLogicalH
            smooth: true
            sizeFollowsSurface: false
            inputEventsEnabled: true
            // CRITICAL: When an XdgPopup or wl_subsurface bubble (e.g. Location/Camera/Mic
            // permission prompt) is open, disable raw touch on shellItem so Qt Quick synthesizes
            // exact wl_pointer clicks for the topmost popup/bubble instead of letting shellItem
            // steal raw touch events underneath it.
            touchEventsEnabled: compositor.openPopupCount === 0 && !hasBubbleSubsurface
            focusOnClick: true
            autoCreatePopupItems: false

            onSurfaceDestroyed: {
                var surviving = null
                if (surfaceContainer) {
                    for (var i = surfaceContainer.children.length - 1; i >= 0; i--) {
                        var ch = surfaceContainer.children[i]
                        if (ch && ch !== shellItem && ch.surface) {
                            surviving = ch
                            break
                        }
                    }
                }
                if (compositor && compositor.activeShellItem === shellItem) {
                    compositor.activeShellItem = surviving
                    compositor.activeToplevel = surviving ? (surviving.toplevelObj || null) : null
                }
                destroy()
                if (surviving) {
                    surviving.forceActiveFocus()
                    if (compositor) Qt.callLater(compositor.syncToplevelSize)
                } else {
                    Qt.quit()
                }
            }

            // Prevent wl_subsurface children from double-scaling inside surfaceContainer (scale: uiScale)
            // and make floating Chromium Views bubbles (WaylandBubble: Location/Camera/Mic prompts)
            // clickable via synthesized wl_pointer events.
            property bool _fixingSubsurfaces: false
            function fixSubsurfaces() {
                if (_fixingSubsurfaces || !compositor || !surfaceContainer) return
                _fixingSubsurfaces = true
                try {
                var inv = 1.0 / Math.max(1, compositor.renderScale)
                var bubbleFound = false
                for (var i = 0; i < children.length; i++) {
                    var c = children[i]
                    if (!c) continue
                    if (c.transformOrigin !== Item.TopLeft) c.transformOrigin = Item.TopLeft
                    if (Math.abs(c.scale - inv) > 0.001) c.scale = inv
                    var scaledW = c.width * inv
                    var scaledH = c.height * inv
                    var hasContent = !c.surface || c.surface.hasContent
                    // Hide any top fullscreen-exit toast ("Press Esc to exit fullscreen")
                    // while keeping taller modal/permission bubbles (~280-360 DIPs tall) intact.
                    var isToast = scaledW >= 180 && scaledH > 0 && scaledH <= 96 && c.y <= 160
                    if (isToast) {
                        if (c.visible) c.visible = false
                        if (c.opacity !== 0) c.opacity = 0
                        if (c.inputEventsEnabled) c.inputEventsEnabled = false
                        continue
                    }
                    // Only treat real modal/permission dialogs (not tiny status bubbles/tooltips) as interactive bubbles
                    var isFloatingBubble = c.visible && hasContent && !isToast
                        && scaledW >= 180 && scaledH >= 110
                        && (scaledW < surfaceContainer.width * 0.95 || scaledH < surfaceContainer.height * 0.95)
                    var nextX = c.x
                    var nextY = c.y
                    if (isFloatingBubble) {
                        if (nextX < 4) {
                            nextX = Math.max(4, Math.round((surfaceContainer.width - scaledW) / 2))
                        }
                        if (nextY < 8) {
                            nextY = 8
                        }
                    }
                    if (scaledW > 0 && nextX + scaledW > surfaceContainer.width) {
                        nextX = Math.max(0, surfaceContainer.width - scaledW)
                    }
                    if (scaledH > 0 && nextY + scaledH > surfaceContainer.height) {
                        nextY = Math.max(0, surfaceContainer.height - scaledH)
                    }
                    if (Math.abs(c.x - nextX) > 0.5) c.x = nextX
                    if (Math.abs(c.y - nextY) > 0.5) c.y = nextY
                    if (isFloatingBubble) {
                        bubbleFound = true
                        c.inputEventsEnabled = true
                        c.touchEventsEnabled = false
                        c.focusOnClick = true
                        c.z = 50
                        if (!c._techwebBubbleFocused) {
                            c._techwebBubbleFocused = true
                            if (typeof c.raise === "function") c.raise()
                            c.forceActiveFocus()
                            if (typeof c.takeFocus === "function") c.takeFocus()
                        }
                    } else {
                        c._techwebBubbleFocused = false
                    }
                    if (!c._techwebFixed) {
                        c._techwebFixed = true
                        c.xChanged.connect(fixSubsurfaces)
                        c.widthChanged.connect(fixSubsurfaces)
                        c.yChanged.connect(fixSubsurfaces)
                        c.heightChanged.connect(fixSubsurfaces)
                        c.visibleChanged.connect(fixSubsurfaces)
                        if (c.surface && c.surface.hasContentChanged) {
                            c.surface.hasContentChanged.connect(fixSubsurfaces)
                        }
                        if (c.surfaceDestroyed) {
                            c.surfaceDestroyed.connect(function() {
                                Qt.callLater(fixSubsurfaces)
                            })
                        }
                    }
                }
                if (hasBubbleSubsurface !== bubbleFound) {
                    hasBubbleSubsurface = bubbleFound
                    if (!bubbleFound && compositor && compositor.activeShellItem) {
                        compositor.activeShellItem.forceActiveFocus()
                    }
                }
                } finally {
                    _fixingSubsurfaces = false
                }
            }

            onChildrenChanged: fixSubsurfaces()
        }
    }

    Component {
        id: popupComponent

        ShellSurfaceItem {
            id: popupItem
            property var xdgPopupObj: null
            property real logicalW: surface ? (surface.bufferSize.width / Math.max(1, surface.bufferScale)) : 0
            property real logicalH: surface ? (surface.bufferSize.height / Math.max(1, surface.bufferScale)) : 0
            width: logicalW
            height: logicalH
            x: {
                var rawX = xdgPopupObj ? xdgPopupObj.configuredGeometry.x : 0
                return Math.max(0, Math.min(Math.max(0, popupContainer.width - width), rawX))
            }
            y: {
                var rawY = xdgPopupObj ? xdgPopupObj.configuredGeometry.y : 0
                return Math.max(0, Math.min(Math.max(0, popupContainer.height - height), rawY))
            }
            sizeFollowsSurface: false
            inputEventsEnabled: true
            // CRITICAL: Chromium Views XdgPopup dialogs expect wl_pointer clicks rather than raw
            // wl_touch; disabling touch on shellItem while openPopupCount > 0 ensures Qt Quick
            // synthesizes exact wl_pointer enter/move/press/release clicks on tap.
            touchEventsEnabled: false
            focusOnClick: true
            autoCreatePopupItems: false

            Component.onCompleted: {
                if (compositor) compositor.openPopupCount = compositor.openPopupCount + 1
            }

            Component.onDestruction: {
                if (compositor) {
                    compositor.openPopupCount = Math.max(0, compositor.openPopupCount - 1)
                    if (compositor.openPopupCount === 0 && compositor.activeShellItem) {
                        compositor.activeShellItem.forceActiveFocus()
                    }
                }
            }

            onSurfaceDestroyed: {
                destroy()
            }
        }
    }

    // === XdgShell Surface Lifecycle ===
    // Binds new Chromium toplevel windows and popups into their respective scaled containers.
    XdgShell {
        id: xdgShell

        onToplevelCreated: {
            compositor.activeToplevel = toplevel
            var item = chromeComponent.createObject(surfaceContainer, {
                "shellSurface": xdgSurface,
                "toplevelObj": toplevel
            })
            compositor.activeShellItem = item
            if (item) {
                item.forceActiveFocus()
            }
            Qt.callLater(compositor.syncToplevelSize)
        }

        onPopupCreated: {
            var pItem = popupComponent.createObject(popupContainer, {
                "shellSurface": xdgSurface,
                "xdgPopupObj": popup
            })
            if (pItem) {
                pItem.forceActiveFocus()
                pItem.takeFocus()
            }
        }
    }
}
