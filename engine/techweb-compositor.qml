// SPDX-License-Identifier: GPL-3.0-or-later
// techweb-compositor.qml - Touch-first Qt 5.15 Wayland XdgShell mobile browser host for Sailfish OS
import QtQuick 2.12
import QtQuick.Window 2.12
import QtWayland.Compositor 1.3

WaylandCompositor {
    id: compositor

    // Immutable Tech Suite package identifier — DO NOT CHANGE across releases
    readonly property string techAppId: "tech.web.com.pl"
    socketName: "wayland-techweb"
    property int uiScale: 3
    property int renderScale: 2
    property int bridgePort: 19222
    property bool isWebApp: false
    property string initialTitle: "Tech-Web"
    property string initialUrl: "https://duckduckgo.com"

    // Live browser state synced from local CDP bridge
    property string currentUrl: initialUrl
    property string currentTitle: initialTitle
    property bool canGoBack: false
    property bool canGoForward: false
    property var openTabs: []
    property var savedBookmarks: [
        { "title": "Onet.pl", "url": "https://onet.pl" },
        { "title": "YouTube Music", "url": "https://music.youtube.com" },
        { "title": "DuckDuckGo", "url": "https://duckduckgo.com" },
        { "title": "GitHub", "url": "https://github.com" },
        { "title": "Wikipedia", "url": "https://pl.m.wikipedia.org" }
    ]

    property var activeToplevel: null
    property var activeShellItem: null
    property int openPopupCount: 0
    property bool addressSheetOpen: false
    property bool webInputOpen: false
    property bool drawerOpen: false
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
    }

    function startUiEventLongPoll() {
        if (bridgePort <= 0) return
        var xhr = new XMLHttpRequest()
        xhr.open("GET", "http://127.0.0.1:" + bridgePort + "/ui/events?since=" + compositor.lastUiVer, true)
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

    function loadBookmarks() {
        bridgeRequest("GET", "/bookmarks", null, function(res) {
            if (res && res.ok && res.bookmarks && res.bookmarks.length > 0) {
                compositor.savedBookmarks = res.bookmarks
            }
        })
    }

    function navigateTo(rawUrl) {
        var cleaned = (rawUrl || "").trim()
        if (!cleaned) return
        addressSheetOpen = false
        drawerOpen = false
        webInputOpen = false
        bridgeRequest("POST", "/navigate", { "url": cleaned }, null)
    }

    function closeAllOverlays() {
        var wasWebInput = webInputOpen
        addressSheetOpen = false
        webInputOpen = false
        drawerOpen = false
        if (wasWebInput) {
            lastWebInputFocused = false
            bridgeRequest("POST", "/blur", {}, null)
        }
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

            // 2. Dim scrim when drawer or address sheet is open
            Rectangle {
                anchors.fill: parent
                z: 40
                color: "#99050912"
                visible: compositor.addressSheetOpen || compositor.drawerOpen
                MouseArea {
                    anchors.fill: parent
                    onClicked: compositor.closeAllOverlays()
                }
            }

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
                                    text: "+ Karta"
                                    color: "#00e5ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.drawerOpen = false
                                        compositor.bridgeRequest("POST", "/newtab", { "url": "https://duckduckgo.com" }, function() {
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
                                    text: "↻ Odśwież"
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
                                    text: "⚙ Opcje"
                                    color: "#a8d8ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: {
                                        compositor.drawerOpen = false
                                        compositor.bridgeRequest("POST", "/open-settings", {}, null)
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
                                    text: "✕ Zamknij"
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

                        // Tech-Calendar + Updates quick action row
                        Row {
                            width: parent.width
                            spacing: 8 * hostWin.s

                            Rectangle {
                                width: (parent.width - 8 * hostWin.s) * 0.56
                                height: 42 * hostWin.s
                                radius: 12 * hostWin.s
                                color: "#0f2a24"
                                border.color: "#2ee59d"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Text {
                                    anchors.centerIn: parent
                                    width: parent.width - 12 * hostWin.s
                                    horizontalAlignment: Text.AlignHCenter
                                    elide: Text.ElideRight
                                    text: "📅 Do Tech-Calendar"
                                    color: "#2ee59d"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: true
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.sendCurrentPageToCalendar()
                                }
                            }

                            Rectangle {
                                width: (parent.width - 8 * hostWin.s) * 0.44
                                height: 42 * hostWin.s
                                radius: 12 * hostWin.s
                                color: compositor.updateAvailable ? "#0d2a3d" : "#172742"
                                border.color: compositor.updateAvailable ? "#00e5ff" : "#2b456e"
                                border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                Text {
                                    anchors.centerIn: parent
                                    width: parent.width - 12 * hostWin.s
                                    horizontalAlignment: Text.AlignHCenter
                                    elide: Text.ElideRight
                                    text: compositor.updateAvailable && compositor.updateLatestVersion.length > 0
                                          ? ("⬆ v" + compositor.updateLatestVersion)
                                          : "⬆ Aktualizacje"
                                    color: compositor.updateAvailable ? "#00e5ff" : "#cfe4ff"
                                    font.pixelSize: 12 * hostWin.s
                                    font.bold: compositor.updateAvailable
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: compositor.openUpdatesPage()
                                }
                            }
                        }

                        // Open Tabs section
                        Text {
                            visible: compositor.openTabs.length > 0
                            text: "OTWARTE KARTY (" + compositor.openTabs.length + ")"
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

                        // Quick Bookmarks section
                        Text {
                            text: "SZYBKIE ZAKŁADKI"
                            color: "#7f9bc2"
                            font.pixelSize: 11 * hostWin.s
                            font.bold: true
                        }

                        Flow {
                            width: drawerCol.width
                            spacing: 8 * hostWin.s

                            Repeater {
                                model: compositor.savedBookmarks
                                delegate: Rectangle {
                                    height: 40 * hostWin.s
                                    width: Math.min(drawerCol.width, bmLabel.implicitWidth + 26 * hostWin.s)
                                    radius: 20 * hostWin.s
                                    color: "#162640"
                                    border.color: "#26406b"
                                    border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                                    Text {
                                        id: bmLabel
                                        anchors.centerIn: parent
                                        text: modelData.title || compositor.displayHost(modelData.url)
                                        color: "#e6f1ff"
                                        font.pixelSize: 13 * hostWin.s
                                    }
                                    MouseArea {
                                        anchors.fill: parent
                                        onClicked: compositor.navigateTo(modelData.url)
                                    }
                                }
                            }
                        }
                    }
                }
            }

            // 4. Thumb-First Address & Search Overlay (sits right above the touch keyboard!)
            Rectangle {
                id: addressDock
                z: 60
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: (compositor.addressSheetOpen || compositor.webInputOpen) ? touchKeyboardLoader.top : parent.bottom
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

                        Text {
                            anchors.left: parent.left
                            anchors.leftMargin: 16 * hostWin.s
                            anchors.verticalCenter: parent.verticalCenter
                            text: "Wpisz adres lub szukaj..."
                            color: "#6f8ab0"
                            font.pixelSize: 14 * hostWin.s
                            visible: urlInput.text.length === 0
                        }

                        Rectangle {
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
                                    urlInput.text = ""
                                    urlInput.forceActiveFocus()
                                }
                            }
                        }
                    }
                }
            }

            // 5. Live Web-Page Keyboard Toolbar (types directly into focused web input without stealing focus!)
            Rectangle {
                id: webInputDock
                z: 60
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: (compositor.addressSheetOpen || compositor.webInputOpen) ? touchKeyboardLoader.top : parent.bottom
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

            // 5d. One-Tap App Update Pill (opens Tech-Web UpdatePage directly)
            Rectangle {
                id: updateBanner
                z: 73
                visible: compositor.updateAvailable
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
                          ? "‹  Wstecz"
                          : (compositor.gesturePreview === "forward"
                             ? "Dalej  ›"
                             : "▲  Karty i zakładki")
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
                        border.color: compositor.gesturePreview.length > 0 ? "#00e5ff" : "#243b61"
                        border.width: Math.max(1, Math.round(hostWin.s * 0.5))

                        Row {
                            anchors.fill: parent
                            anchors.leftMargin: 14 * hostWin.s
                            anchors.rightMargin: 14 * hostWin.s
                            spacing: 6 * hostWin.s

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.currentUrl.indexOf("https://") === 0 ? "🔒" : "🌐"
                                font.pixelSize: 12 * hostWin.s
                            }

                            Text {
                                width: parent.width - 22 * hostWin.s
                                anchors.verticalCenter: parent.verticalCenter
                                text: compositor.displayHost(compositor.currentUrl)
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

                            onPressed: {
                                startX = mouse.x
                                startY = mouse.y
                                dragged = false
                                compositor.gesturePreview = ""
                            }

                            onPositionChanged: {
                                var dx = mouse.x - startX
                                var dy = mouse.y - startY
                                var thresh = 26 * hostWin.s
                                if (Math.abs(dx) > 10 * hostWin.s || Math.abs(dy) > 10 * hostWin.s) {
                                    dragged = true
                                }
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
                                var act = compositor.gesturePreview
                                compositor.gesturePreview = ""
                                if (act === "back") {
                                    compositor.drawerOpen = false
                                    compositor.bridgeRequest("POST", "/back", {}, function() { compositor.pollState() })
                                } else if (act === "forward") {
                                    compositor.drawerOpen = false
                                    compositor.bridgeRequest("POST", "/forward", {}, function() { compositor.pollState() })
                                } else if (act === "drawer") {
                                    compositor.pollState()
                                    compositor.drawerOpen = !compositor.drawerOpen
                                } else if (!dragged) {
                                    compositor.drawerOpen = false
                                    compositor.webInputOpen = false
                                    compositor.addressSheetOpen = true
                                    urlInput.text = compositor.currentUrl
                                    urlInput.forceActiveFocus()
                                    urlInput.selectAll()
                                }
                            }

                            onCanceled: {
                                compositor.gesturePreview = ""
                            }
                        }
                    }

                    // Keyboard toggle for web forms
                    Rectangle {
                        width: 42 * hostWin.s
                        height: parent.height
                        color: "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "⌨"
                            color: "#00e5ff"
                            font.pixelSize: 20 * hostWin.s
                        }
                        MouseArea {
                            anchors.fill: parent
                            onClicked: {
                                compositor.drawerOpen = false
                                compositor.addressSheetOpen = false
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

            // 7. Lazy-loaded Pure-QML Touch Keyboard (zero scene-graph overhead when closed!)
            Loader {
                id: touchKeyboardLoader
                z: 100
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                height: active ? Math.round(236 * hostWin.s) : 0
                active: compositor.addressSheetOpen || compositor.webInputOpen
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
                    if (compositor.addressSheetOpen) {
                        urlInput.text = urlInput.text + out
                    } else if (compositor.webInputOpen) {
                        compositor.bridgeRequest("POST", "/text", { "text": out, "enter": false }, null)
                    }
                }

                function doBackspace() {
                    if (compositor.addressSheetOpen) {
                        if (urlInput.text.length > 0) {
                            urlInput.text = urlInput.text.slice(0, urlInput.text.length - 1)
                        }
                    } else if (compositor.webInputOpen) {
                        compositor.bridgeRequest("POST", "/key", { "key": "Backspace" }, null)
                    }
                }

                function doSubmit() {
                    accentPickerVisible = false
                    if (compositor.addressSheetOpen) {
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
                if (compositor.activeShellItem === shellItem) {
                    compositor.activeShellItem = surviving
                    compositor.activeToplevel = surviving ? (surviving.toplevelObj || null) : null
                }
                destroy()
                if (surviving) {
                    surviving.forceActiveFocus()
                    Qt.callLater(compositor.syncToplevelSize)
                } else {
                    Qt.quit()
                }
            }

            // Prevent wl_subsurface children from double-scaling inside surfaceContainer (scale: uiScale)
            // and make floating Chromium Views bubbles (WaylandBubble: Location/Camera/Mic prompts)
            // clickable via synthesized wl_pointer events.
            function fixSubsurfaces() {
                if (!compositor || !surfaceContainer) return
                var inv = 1.0 / Math.max(1, compositor.renderScale)
                var bubbleFound = false
                for (var i = 0; i < children.length; i++) {
                    var c = children[i]
                    if (!c) continue
                    c.transformOrigin = Item.TopLeft
                    c.scale = inv
                    var scaledW = c.width * inv
                    var scaledH = c.height * inv
                    var hasContent = !c.surface || c.surface.hasContent
                    // Hide any top fullscreen-exit toast ("Press Esc to exit fullscreen")
                    // while keeping taller modal/permission bubbles (~280-360 DIPs tall) intact.
                    var isToast = scaledW >= 180 && scaledH > 0 && scaledH <= 96 && c.y <= 160
                    if (isToast) {
                        c.visible = false
                        c.opacity = 0
                        c.inputEventsEnabled = false
                        continue
                    }
                    // Only treat real modal/permission dialogs (not tiny status bubbles/tooltips) as interactive bubbles
                    var isFloatingBubble = c.visible && hasContent && !isToast
                        && scaledW >= 180 && scaledH >= 110
                        && (scaledW < surfaceContainer.width * 0.95 || scaledH < surfaceContainer.height * 0.95)
                    if (isFloatingBubble) {
                        if (c.x < 4) {
                            c.x = Math.max(4, Math.round((surfaceContainer.width - scaledW) / 2))
                        }
                        if (c.y < 8) {
                            c.y = 8
                        }
                    }
                    if (scaledW > 0 && c.x + scaledW > surfaceContainer.width) {
                        c.x = Math.max(0, surfaceContainer.width - scaledW)
                    }
                    if (scaledH > 0 && c.y + scaledH > surfaceContainer.height) {
                        c.y = Math.max(0, surfaceContainer.height - scaledH)
                    }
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
