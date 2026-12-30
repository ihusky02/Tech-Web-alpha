// SPDX-License-Identifier: GPL-3.0-or-later
// Drop-in Tech-Web settings page embedded in Sailfish OS Settings -> TechApps,
// unifying Parental Control (profiles, 6-digit PIN, audit logs) with search, GPU, DRM, permissions, and updates.
import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5

Page {
    id: page

    // === Settings State, Option Models & Control Synchronization ===
    // Holds live browser/parental config, dropdown option catalogs, and helpers mapping values to Silica controls.
    allowedOrientations: Orientation.All
    property string uiLang: Qt.locale().name.slice(0, 2).toLowerCase()
    property bool guardianUnlocked: false
    property string guardianPin: ""
    property string pinBanner: ""
    property string pinError: ""
    property string generatedRecoveryCode: ""
    property bool showRecoveryReset: false
    property bool showPinChangeForm: false
    property int lockoutRemain: 0

    readonly property var parental: cfg.parental || ({
        setupCompleted: false,
        activeProfile: "adult",
        isChild: false,
        pinConfigured: false,
        lockedRemainingSec: 0,
        unreadBypassCount: 0,
        totalFailedPins: 0,
        visitsToday: 0,
        blockedToday: 0,
        logFullUrl: true,
        retentionDays: 30,
        blockInternalPages: true,
        tamperDetected: false
    })
    readonly property bool isChildLocked: !!parental.isChild && !guardianUnlocked

    property var cfg: ({
        "version": "0.2.7",
        "engineInstalled": false,
        "searchEngine": "google",
        "searchEngineName": "Google",
        "gpuModel": "",
        "gpuMode": "auto",
        "effectiveMode": "software",
        "recommendedMode": "software",
        "scaleOverride": 0.0,
        "scaleFactor": 3.0,
        "defaultUa": "mobile",
        "drmInstalled": false,
        "drmEnabled": false,
        "sitePermissions": {
            "geolocation": 3,
            "media_stream_camera": 3,
            "media_stream_mic": 3,
            "sensors": 2,
            "notifications": 2,
            "clipboard": 3
        },
        "updateChannel": "stable",
        "crashFallbackCount": 0,
        "parental": {
            "setupCompleted": false,
            "activeProfile": "adult",
            "isChild": false,
            "pinConfigured": false,
            "lockedRemainingSec": 0,
            "unreadBypassCount": 0,
            "totalFailedPins": 0,
            "visitsToday": 0,
            "blockedToday": 0,
            "logFullUrl": true,
            "retentionDays": 30,
            "blockInternalPages": true,
            "tamperDetected": false
        }
    })

    readonly property var searchEngineOptions: [
        { "id": "google",     "name": "Google" },
        { "id": "duckduckgo", "name": "DuckDuckGo" },
        { "id": "startpage",  "name": "Startpage" },
        { "id": "brave",      "name": "Brave Search" },
        { "id": "ecosia",     "name": "Ecosia" },
        { "id": "qwant",      "name": "Qwant" },
        { "id": "bing",       "name": "Bing" }
    ]

    readonly property var gpuModes: [
        { "id": "auto",        "pl": "Automatyczny",          "en": "Automatic" },
        { "id": "accelerated", "pl": "Akcelerowany EGL",      "en": "Accelerated EGL" },
        { "id": "safe_gles",   "pl": "Bezpieczny ANGLE GLES", "en": "Safe ANGLE GLES" },
        { "id": "software",    "pl": "Programowy (CPU)",      "en": "Software (CPU)" }
    ]

    readonly property var scaleOptions: [
        { "val": 0.0, "pl": "Automatyczna",         "en": "Automatic" },
        { "val": 2.0, "pl": "2.0x (Więcej treści)", "en": "2.0x (Compact)" },
        { "val": 2.5, "pl": "2.5x (Zbalansowana)",  "en": "2.5x (Balanced)" },
        { "val": 3.0, "pl": "3.0x (Komfortowa)",    "en": "3.0x (Comfortable)" },
        { "val": 3.5, "pl": "3.5x (Duża)",          "en": "3.5x (Large)" }
    ]

    readonly property var retentionOptions: [7, 14, 30, 90]

    function t(plStr, enStr) {
        return uiLang === "pl" ? plStr : enStr
    }

    function permToIndex(val) {
        if (val === 1) return 1
        if (val === 2) return 2
        return 0
    }

    function syncControls() {
        var sei = 0
        var curSe = String(cfg.searchEngine || "google")
        for (var k = 0; k < searchEngineOptions.length; k++) {
            if (searchEngineOptions[k].id === curSe) { sei = k; break }
        }
        searchEngineCombo.currentIndex = sei

        var gi = 0
        for (var i = 0; i < gpuModes.length; i++) {
            if (gpuModes[i].id === cfg.gpuMode) { gi = i; break }
        }
        gpuCombo.currentIndex = gi

        var si = 0
        var so = Number(cfg.scaleOverride) || 0.0
        for (var j = 0; j < scaleOptions.length; j++) {
            if (Math.abs(scaleOptions[j].val - so) < 0.05) { si = j; break }
        }
        scaleCombo.currentIndex = si
        uaCombo.currentIndex = cfg.defaultUa === "desktop" ? 1 : 0
        chCombo.currentIndex = cfg.updateChannel === "alpha" ? 1 : 0

        var p = cfg.sitePermissions || {}
        geoCombo.currentIndex = permToIndex(p.geolocation)
        camCombo.currentIndex = permToIndex(p.media_stream_camera)
        micCombo.currentIndex = permToIndex(p.media_stream_mic)
        notiCombo.currentIndex = permToIndex(p.notifications)
        clipCombo.currentIndex = permToIndex(p.clipboard)

        var rd = Number((cfg.parental && cfg.parental.retentionDays) || 30)
        var ri = retentionOptions.indexOf(rd)
        retentionCombo.currentIndex = ri >= 0 ? ri : 2
        lockoutRemain = Number((cfg.parental && cfg.parental.lockedRemainingSec) || 0)
    }

    function mapParentalError(res) {
        var code = (res && (res.errorCode || res.error)) ? String(res.errorCode || res.error) : ""
        var rem = Number((res && res.lockedRemainingSec) || 0)
        if (code === "pin_locked" || rem > 0) {
            return page.t(
                "Zbyt wiele prób! Blokada na " + rem + " s (zapisano w logach).",
                "Too many attempts! Locked for " + rem + "s (logged)."
            )
        }
        if (code === "wrong_pin") {
            return page.t(
                "Nieprawidłowy 6-cyfrowy PIN (próba zapisana w dzienniku).",
                "Wrong 6-digit PIN (attempt logged)."
            )
        }
        if (code === "pin_6digits") {
            return page.t("PIN musi mieć dokładnie 6 cyfr (0–9).", "PIN must be exactly 6 digits (0–9).")
        }
        if (code === "wrong_recovery_code") {
            return page.t(
                "Nieprawidłowy kod odzyskiwania (próba zapisana w dzienniku).",
                "Invalid recovery code (attempt logged)."
            )
        }
        if (code === "recovery_not_available") {
            return page.t("Kod odzyskiwania nie jest dostępny.", "Recovery code is not available.")
        }
        if (code === "pin_required_before_child") {
            return page.t("Najpierw ustaw 6-cyfrowy PIN opiekuna.", "Set a 6-digit Guardian PIN first.")
        }
        return page.t("Operacja nie powiodła się.", "Operation failed.")
    }

    // === Guardian PIN Actions, Profile Switching & PyOtherSide Bridge ===
    // Invokes techweb_settings_helper.py for unlocking, PIN setup/reset, profile switching, and policy patches.
    function reloadSettings() {
        py.call("techweb_settings_helper.get_settings", [], function(res) {
            if (res) {
                page.cfg = res
                if (res.systemLang && String(res.systemLang).length >= 2) {
                    page.uiLang = String(res.systemLang).slice(0, 2).toLowerCase()
                }
                page.syncControls()
            }
        })
    }

    function savePatch(patch) {
        if (page.isChildLocked) {
            page.pinError = page.t("Odblokuj strefę opiekuna 6-cyfrowym PIN-em.", "Unlock Guardian Zone with 6-digit PIN first.")
            return
        }
        py.call("techweb_settings_helper.save_settings", [patch, page.guardianPin], function(res) {
            if (res) {
                page.cfg = res
                page.syncControls()
            }
        })
    }

    function savePerm(key, val) {
        var p = {}
        p[key] = val
        savePatch({ "sitePermissions": p })
    }

    function doUnlockGuardian() {
        pinError = ""
        pinBanner = ""
        var entered = unlockPinField.text.trim()
        py.call("techweb_settings_helper.unlock_guardian", [entered], function(res) {
            unlockPinField.text = ""
            if (res && res.ok) {
                page.guardianUnlocked = true
                page.guardianPin = entered
                page.lockoutRemain = 0
                page.pinBanner = page.t("Strefa opiekuna odblokowana", "Guardian zone unlocked")
                page.reloadSettings()
            } else {
                var rem = Number((res && res.lockedRemainingSec) || 0)
                page.lockoutRemain = rem
                page.pinError = page.mapParentalError(res)
                page.reloadSettings()
            }
        })
    }

    function doSetInitialOrNewPin(isInitial) {
        pinError = ""
        pinBanner = ""
        var p1 = isInitial ? initPin1.text.trim() : newPin1.text.trim()
        var p2 = isInitial ? initPin2.text.trim() : newPin2.text.trim()
        if (!/^[0-9]{6}$/.test(p1)) {
            pinError = page.t("PIN musi mieć dokładnie 6 cyfr (0–9).", "PIN must be exactly 6 digits (0–9).")
            return
        }
        if (p1 !== p2) {
            pinError = page.t("Wpisane kody PIN nie są takie same.", "PINs do not match.")
            return
        }
        var curPin = isInitial ? "" : page.guardianPin
        var recCode = showRecoveryReset ? recoveryCodeField.text.trim() : ""
        py.call("techweb_settings_helper.setup_or_change_pin", [p1, curPin, recCode], function(res) {
            if (res && res.ok) {
                page.guardianPin = p1
                page.guardianUnlocked = true
                page.showPinChangeForm = false
                page.showRecoveryReset = false
                initPin1.text = ""
                initPin2.text = ""
                newPin1.text = ""
                newPin2.text = ""
                recoveryCodeField.text = ""
                page.generatedRecoveryCode = res.recoveryCode || ""
                page.pinBanner = page.t("Zapisano 6-cyfrowy PIN opiekuna", "6-digit Guardian PIN saved")
                page.reloadSettings()
            } else {
                page.pinError = page.mapParentalError(res)
            }
        })
    }

    function doSwitchProfile(targetProf) {
        pinError = ""
        pinBanner = ""
        py.call("techweb_settings_helper.switch_profile", [targetProf, page.guardianPin], function(res) {
            if (res && res.ok) {
                page.pinBanner = targetProf === "child"
                                 ? page.t("Aktywowano profil Dziecko 🔒", "Child profile activated 🔒")
                                 : page.t("Przełączono na profil Dorosły", "Switched to Adult profile")
                if (targetProf === "child") {
                    page.guardianUnlocked = false
                    page.guardianPin = ""
                }
                page.reloadSettings()
            } else {
                page.pinError = page.mapParentalError(res)
            }
        })
    }

    function saveParentalPatch(patch) {
        py.call("techweb_settings_helper.update_parental_settings", [page.guardianPin, patch], function(res) {
            if (res && res.ok) {
                page.reloadSettings()
            }
        })
    }

    Timer {
        interval: 1000
        repeat: true
        running: page.lockoutRemain > 0
        onTriggered: {
            if (page.lockoutRemain > 0) page.lockoutRemain -= 1
        }
    }

    onStatusChanged: {
        if (status === PageStatus.Active && py.ready) {
            page.reloadSettings()
        }
    }

    Component.onDestruction: {
        guardianUnlocked = false
        guardianPin = ""
    }

    Python {
        id: py
        property bool ready: false
        Component.onCompleted: {
            addImportPath("/usr/share/techapps-settings/apps.d")
            importModule("techweb_settings_helper", function() {
                py.ready = true
                page.reloadSettings()
            })
        }
    }

    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingSmall

            PageHeader {
                title: "Tech-Web"
                description: "v" + cfg.version + " • " + (page.parental.isChild ? page.t("Profil: Dziecko 🔒", "Profile: Child 🔒") : page.t("Profil: Dorosły", "Profile: Adult"))
            }

            // === Parental Control, Guardian Zone & PIN Management ===
            // Displays active profile status, security alerts, PIN setup/unlock/recovery flows, and child logging policies.
            SectionHeader {
                text: page.t("Kontrola rodzicielska i profile", "Parental Control & Profiles")
            }

            // Status & Security Alert Card
            Rectangle {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                height: pStatusCol.height + Theme.paddingMedium * 2
                radius: Theme.paddingLarge
                color: page.parental.isChild
                       ? Theme.rgba("#2ee59d", 0.15)
                       : Theme.rgba(Theme.highlightBackgroundColor, 0.12)
                border.width: 1
                border.color: (page.parental.unreadBypassCount > 0 || page.parental.tamperDetected)
                              ? "#ff6b81"
                              : (page.parental.isChild ? Theme.rgba("#2ee59d", 0.55) : Theme.rgba(Theme.highlightColor, 0.35))

                Column {
                    id: pStatusCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        leftMargin: Theme.paddingMedium
                        rightMargin: Theme.paddingMedium
                    }
                    spacing: Theme.paddingSmall / 2

                    Label {
                        width: parent.width
                        text: page.parental.isChild
                              ? page.t("Aktywny profil: Dziecko 🔒", "Active profile: Child 🔒")
                              : page.t("Aktywny profil: Dorosły", "Active profile: Adult")
                        font.pixelSize: Theme.fontSizeSmall
                        font.bold: true
                        color: page.parental.isChild ? "#2ee59d" : Theme.primaryColor
                    }

                    Label {
                        width: parent.width
                        text: page.parental.pinConfigured
                              ? page.t(
                                  "6-cyfrowy PIN ustawiony • Wizyty dziś (Dziecko): " + (page.parental.visitsToday || 0),
                                  "6-digit PIN active • Child visits today: " + (page.parental.visitsToday || 0)
                                )
                              : page.t("PIN opiekuna nie jest jeszcze ustawiony.", "Guardian PIN is not set yet.")
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: Theme.secondaryColor
                        wrapMode: Text.Wrap
                    }

                    Label {
                        visible: (page.parental.unreadBypassCount || 0) > 0 || !!page.parental.tamperDetected
                        width: parent.width
                        text: page.parental.tamperDetected
                              ? page.t("⚠ WYKRYTO INGERENCJĘ W LOGI! Odblokuj strefę opiekuna, aby sprawdzić.", "⚠ LOG TAMPER DETECTED! Unlock Guardian Zone to inspect.")
                              : page.t(
                                  "⚠ Nowe próby obejścia / błędny PIN: " + page.parental.unreadBypassCount + " — sprawdź dziennik po wpisaniu PIN-u.",
                                  "⚠ New bypass / wrong PIN attempts: " + page.parental.unreadBypassCount + " — check audit log with PIN."
                                )
                        font.pixelSize: Theme.fontSizeExtraSmall
                        font.bold: true
                        color: "#ff6b81"
                        wrapMode: Text.Wrap
                    }
                }
            }

            // One-time recovery code display right after PIN creation/change
            Rectangle {
                visible: page.generatedRecoveryCode.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                height: recBoxCol.height + Theme.paddingMedium * 2
                radius: Theme.paddingLarge
                color: Theme.rgba("#00e5ff", 0.14)
                border.width: 1
                border.color: "#00e5ff"

                Column {
                    id: recBoxCol
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        margins: Theme.paddingMedium
                    }
                    spacing: Theme.paddingSmall / 2

                    Label {
                        width: parent.width
                        text: page.t("Zapisz jednorazowy kod odzyskiwania PIN-u:", "Save your one-time PIN Recovery Code:")
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: "#00e5ff"
                        wrapMode: Text.Wrap
                    }
                    Label {
                        width: parent.width
                        horizontalAlignment: Text.AlignHCenter
                        text: page.generatedRecoveryCode
                        font.pixelSize: Theme.fontSizeLarge
                        font.bold: true
                        color: Theme.primaryColor
                    }
                }
            }

            Label {
                visible: page.pinBanner.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: page.pinBanner
                font.pixelSize: Theme.fontSizeExtraSmall
                color: "#2ee59d"
                wrapMode: Text.Wrap
            }

            Label {
                visible: page.pinError.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: page.pinError
                font.pixelSize: Theme.fontSizeExtraSmall
                color: "#ff6b81"
                wrapMode: Text.Wrap
            }

            // Quick 1-tap switch Adult -> Child (only shown while Guardian Zone is locked to avoid duplicate button)
            BackgroundItem {
                visible: !page.parental.isChild && !!page.parental.pinConfigured && !page.guardianUnlocked
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                height: Theme.itemSizeSmall
                onClicked: page.doSwitchProfile("child")

                Rectangle {
                    anchors.fill: parent
                    radius: height / 2
                    color: parent.highlighted ? Theme.rgba("#2ee59d", 0.30) : Theme.rgba("#2ee59d", 0.16)
                    border.width: 1
                    border.color: Theme.rgba("#2ee59d", 0.65)

                    Label {
                        anchors.centerIn: parent
                        text: page.t("Przełącz na profil Dziecko 🔒", "Switch to Child Profile 🔒")
                        font.pixelSize: Theme.fontSizeSmall
                        font.bold: true
                        color: "#2ee59d"
                    }
                }
            }

            // Initial 6-digit PIN setup (when no PIN is configured yet)
            Column {
                visible: !page.parental.pinConfigured
                width: parent.width
                spacing: Theme.paddingMedium

                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: page.t(
                        "Aby uruchomić profil Dziecko, zbieranie logów odwiedzonych stron i alerty prób obejścia, ustaw 6-cyfrowy PIN opiekuna:",
                        "To enable Child profile, visited sites logging and bypass alerts, set a 6-digit Guardian PIN:"
                    )
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: Theme.secondaryColor
                    wrapMode: Text.Wrap
                }

                TextField {
                    id: initPin1
                    width: parent.width
                    label: page.t("Nowy 6-cyfrowy PIN opiekuna", "New 6-digit Guardian PIN")
                    placeholderText: "••••••"
                    echoMode: TextInput.Password
                    maximumLength: 6
                    inputMethodHints: Qt.ImhDigitsOnly
                }

                TextField {
                    id: initPin2
                    width: parent.width
                    label: page.t("Potwierdź 6-cyfrowy PIN", "Confirm 6-digit PIN")
                    placeholderText: "••••••"
                    echoMode: TextInput.Password
                    maximumLength: 6
                    inputMethodHints: Qt.ImhDigitsOnly
                }

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: page.doSetInitialOrNewPin(true)

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                        border.width: 1
                        border.color: Theme.rgba("#00e5ff", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: page.t("Zapisz PIN opiekuna", "Save Guardian PIN")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#00e5ff"
                        }
                    }
                }
            }

            // Guardian Zone Unlock Form (when PIN is configured and not yet unlocked)
            Column {
                visible: !!page.parental.pinConfigured && !page.guardianUnlocked
                width: parent.width
                spacing: Theme.paddingMedium

                TextField {
                    id: unlockPinField
                    visible: !page.showRecoveryReset
                    width: parent.width
                    enabled: page.lockoutRemain <= 0
                    label: page.lockoutRemain > 0
                           ? page.t("Blokada czasowa: " + page.lockoutRemain + " s", "Locked out: " + page.lockoutRemain + "s")
                           : page.t("Wpisz 6-cyfrowy PIN opiekuna", "Enter 6-digit Guardian PIN")
                    placeholderText: "••••••"
                    echoMode: TextInput.Password
                    maximumLength: 6
                    inputMethodHints: Qt.ImhDigitsOnly
                    EnterKey.iconSource: "image://theme/icon-m-enter-accept"
                    EnterKey.onClicked: page.doUnlockGuardian()
                }

                BackgroundItem {
                    visible: !page.showRecoveryReset
                    enabled: page.lockoutRemain <= 0
                    opacity: enabled ? 1.0 : 0.45
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: page.doUnlockGuardian()

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                        border.width: 1
                        border.color: Theme.rgba("#00e5ff", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: page.t("Odblokuj strefę opiekuna", "Unlock Guardian Zone")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#00e5ff"
                        }
                    }
                }

                // Optional Recovery Code reset flow
                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeExtraSmall
                    onClicked: page.showRecoveryReset = !page.showRecoveryReset
                    Label {
                        anchors.centerIn: parent
                        text: page.showRecoveryReset
                              ? page.t("Wróć do wpisywania PIN-u", "Back to PIN entry")
                              : page.t("Zapomniałeś PIN-u? Użyj kodu odzyskiwania", "Forgot PIN? Use recovery code")
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: Theme.highlightColor
                    }
                }

                Column {
                    visible: page.showRecoveryReset
                    width: parent.width
                    spacing: Theme.paddingMedium

                    TextField {
                        id: recoveryCodeField
                        width: parent.width
                        label: page.t("Kod odzyskiwania (np. ABCD-2345)", "Recovery code (e.g. ABCD-2345)")
                        placeholderText: "XXXX-XXXX"
                    }

                    TextField {
                        id: newPin1
                        width: parent.width
                        label: page.t("Nowy 6-cyfrowy PIN", "New 6-digit PIN")
                        placeholderText: "••••••"
                        echoMode: TextInput.Password
                        maximumLength: 6
                        inputMethodHints: Qt.ImhDigitsOnly
                    }

                    TextField {
                        id: newPin2
                        width: parent.width
                        label: page.t("Potwierdź nowy PIN", "Confirm new PIN")
                        placeholderText: "••••••"
                        echoMode: TextInput.Password
                        maximumLength: 6
                        inputMethodHints: Qt.ImhDigitsOnly
                    }

                    BackgroundItem {
                        x: Theme.horizontalPageMargin
                        width: parent.width - Theme.horizontalPageMargin * 2
                        height: Theme.itemSizeSmall
                        onClicked: page.doSetInitialOrNewPin(false)

                        Rectangle {
                            anchors.fill: parent
                            radius: height / 2
                            color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                            border.width: 1
                            border.color: Theme.rgba("#00e5ff", 0.65)

                            Label {
                                anchors.centerIn: parent
                                text: page.t("Zresetuj PIN kodem", "Reset PIN with code")
                                font.pixelSize: Theme.fontSizeSmall
                                font.bold: true
                                color: "#00e5ff"
                            }
                        }
                    }
                }
            }

            // Unlocked Guardian Controls
            Column {
                visible: !!page.parental.pinConfigured && page.guardianUnlocked
                width: parent.width
                spacing: Theme.paddingMedium

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: {
                        pageStack.push(Qt.resolvedUrl("TechWebAuditPage.qml"), {
                            "guardianPin": page.guardianPin,
                            "uiLang": page.uiLang
                        })
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.15)
                        border.width: 1
                        border.color: Theme.rgba("#00e5ff", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: page.t("Dziennik stron i prób obejścia", "Visited Sites & Bypass Log")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#00e5ff"
                        }
                    }
                }

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: page.doSwitchProfile(page.parental.isChild ? "adult" : "child")

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#2ee59d", 0.30) : Theme.rgba("#2ee59d", 0.15)
                        border.width: 1
                        border.color: Theme.rgba("#2ee59d", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: page.parental.isChild
                                  ? page.t("Przełącz na profil Dorosły", "Switch to Adult Profile")
                                  : page.t("Przełącz na profil Dziecko 🔒", "Switch to Child Profile 🔒")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#2ee59d"
                        }
                    }
                }

                TextSwitch {
                    text: page.t("Zapisuj pełne adresy URL", "Log full page URLs")
                    description: page.t(
                        "Gdy wyłączone, zapisywana jest wyłącznie nazwa domeny (dotyczy tylko profilu Dziecko).",
                        "When disabled, only the domain name is stored (applies to Child profile only)."
                    )
                    checked: !!page.parental.logFullUrl
                    onClicked: page.saveParentalPatch({ "logFullUrl": checked })
                }

                TextSwitch {
                    text: page.t("Blokuj strony wewnętrzne (chrome://)", "Block internal pages (chrome://)")
                    description: page.t(
                        "Blokuje i raportuje próby wejścia w ustawienia/rozszerzenia silnika z profilu Dziecko.",
                        "Blocks and logs attempts to open engine settings/extensions from Child profile."
                    )
                    checked: !!page.parental.blockInternalPages
                    onClicked: page.saveParentalPatch({ "blockInternalPages": checked })
                }

                ComboBox {
                    id: retentionCombo
                    label: page.t("Przechowywanie logów", "Log retention")
                    menu: ContextMenu {
                        Repeater {
                            model: page.retentionOptions
                            delegate: MenuItem {
                                text: modelData + " " + page.t("dni", "days")
                                onClicked: page.saveParentalPatch({ "retentionDays": modelData })
                            }
                        }
                    }
                }

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: page.showPinChangeForm = !page.showPinChangeForm

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba(Theme.highlightBackgroundColor, 0.30) : Theme.rgba(Theme.highlightBackgroundColor, 0.16)
                        border.width: 1
                        border.color: Theme.rgba(Theme.highlightColor, 0.45)

                        Label {
                            anchors.centerIn: parent
                            text: page.showPinChangeForm
                                  ? page.t("Anuluj zmianę PIN-u", "Cancel PIN change")
                                  : page.t("Zmień 6-cyfrowy PIN", "Change 6-digit PIN")
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.primaryColor
                        }
                    }
                }

                Column {
                    visible: page.showPinChangeForm
                    width: parent.width
                    spacing: Theme.paddingMedium

                    TextField {
                        id: chgPin1
                        width: parent.width
                        label: page.t("Nowy 6-cyfrowy PIN", "New 6-digit PIN")
                        placeholderText: "••••••"
                        echoMode: TextInput.Password
                        maximumLength: 6
                        inputMethodHints: Qt.ImhDigitsOnly
                    }
                    TextField {
                        id: chgPin2
                        width: parent.width
                        label: page.t("Potwierdź nowy PIN", "Confirm new PIN")
                        placeholderText: "••••••"
                        echoMode: TextInput.Password
                        maximumLength: 6
                        inputMethodHints: Qt.ImhDigitsOnly
                    }
                    BackgroundItem {
                        x: Theme.horizontalPageMargin
                        width: parent.width - Theme.horizontalPageMargin * 2
                        height: Theme.itemSizeSmall
                        onClicked: {
                            newPin1.text = chgPin1.text
                            newPin2.text = chgPin2.text
                            chgPin1.text = ""
                            chgPin2.text = ""
                            page.doSetInitialOrNewPin(false)
                        }

                        Rectangle {
                            anchors.fill: parent
                            radius: height / 2
                            color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                            border.width: 1
                            border.color: Theme.rgba("#00e5ff", 0.65)

                            Label {
                                anchors.centerIn: parent
                                text: page.t("Zapisz nowy PIN", "Save new PIN")
                                font.pixelSize: Theme.fontSizeSmall
                                font.bold: true
                                color: "#00e5ff"
                            }
                        }
                    }
                }

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: {
                        page.guardianUnlocked = false
                        page.guardianPin = ""
                        page.showPinChangeForm = false
                        page.generatedRecoveryCode = ""
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba(Theme.highlightBackgroundColor, 0.30) : Theme.rgba(Theme.highlightBackgroundColor, 0.14)
                        border.width: 1
                        border.color: Theme.rgba(Theme.highlightColor, 0.40)

                        Label {
                            anchors.centerIn: parent
                            text: page.t("Zablokuj strefę opiekuna", "Lock Guardian Zone")
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.primaryColor
                        }
                    }
                }
            }

            // Lock banner over engine settings when in Child mode
            Label {
                visible: page.isChildLocked
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: page.t(
                    "🔒 Poniższe ustawienia silnika i uprawnień są zablokowane w profilu Dziecko — odblokuj strefę opiekuna PIN-em powyżej, aby je zmienić.",
                    "🔒 Engine & permission settings below are locked in Child profile — unlock Guardian Zone with PIN above to edit."
                )
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryHighlightColor
                wrapMode: Text.Wrap
            }

            // === Browser Engine, Search, Graphics, DRM, Permissions & Updates ===
            // Exposes general Tech-Web configuration, automatically PIN-locked whenever Child mode is active.
            Column {
                width: parent.width
                spacing: Theme.paddingSmall
                enabled: !page.isChildLocked
                opacity: page.isChildLocked ? 0.45 : 1.0

                SectionHeader {
                    text: page.t("Wyszukiwarka", "Search Engine")
                }

                ComboBox {
                    id: searchEngineCombo
                    label: page.t("Domyślna wyszukiwarka", "Default Search Engine")
                    description: page.t(
                        "Używana w pasku adresu i przy otwieraniu nowych kart (działa natychmiast).",
                        "Used for address bar searches and new tabs (applies immediately)."
                    )
                    menu: ContextMenu {
                        Repeater {
                            model: page.searchEngineOptions
                            delegate: MenuItem {
                                text: modelData.name
                                onClicked: page.savePatch({ "searchEngine": modelData.id })
                            }
                        }
                    }
                }

                SectionHeader {
                    text: page.t("Grafika i wyświetlanie", "Graphics & Display")
                }

                DetailItem {
                    label: page.t("Silnik Chromium", "Chromium Engine")
                    value: cfg.engineInstalled ? page.t("Zainstalowany", "Installed") : page.t("Brak", "Not installed")
                }

                DetailItem {
                    label: page.t("Aktywny tryb GPU", "Effective GPU Mode")
                    value: cfg.effectiveMode + " (" + page.t("skala ", "scale ") + cfg.scaleFactor + "x)"
                }

                ComboBox {
                    id: gpuCombo
                    label: page.t("Preferowany tryb GPU", "Preferred GPU Mode")
                    menu: ContextMenu {
                        Repeater {
                            model: page.gpuModes
                            delegate: MenuItem {
                                text: page.t(modelData.pl, modelData.en)
                                onClicked: page.savePatch({ "gpuMode": modelData.id })
                            }
                        }
                    }
                }

                ComboBox {
                    id: scaleCombo
                    label: page.t("Skala interfejsu", "UI Scale Factor")
                    menu: ContextMenu {
                        Repeater {
                            model: page.scaleOptions
                            delegate: MenuItem {
                                text: page.t(modelData.pl, modelData.en)
                                onClicked: page.savePatch({ "scaleOverride": modelData.val })
                            }
                        }
                    }
                }

                ComboBox {
                    id: uaCombo
                    label: page.t("Domyślny User-Agent", "Default User-Agent")
                    menu: ContextMenu {
                        MenuItem {
                            text: page.t("Mobilny (Android / Sailfish)", "Mobile (Android / Sailfish)")
                            onClicked: page.savePatch({ "defaultUa": "mobile" })
                        }
                        MenuItem {
                            text: page.t("Komputerowy (Desktop)", "Desktop")
                            onClicked: page.savePatch({ "defaultUa": "desktop" })
                        }
                    }
                }

                SectionHeader {
                    text: "Widevine DRM (L3)"
                }

                TextSwitch {
                    text: page.t("Włącz Widevine DRM", "Enable Widevine DRM")
                    description: cfg.drmInstalled
                                 ? page.t("Moduł Widevine L3 zainstalowany (współdzielony również z Tech-Music).", "Widevine L3 CDM installed (also shared with Tech-Music).")
                                 : page.t("Moduł Widevine nie jest jeszcze zainstalowany — zainstaluj go z poziomu aplikacji Tech-Web.", "Widevine CDM is not installed yet — install it inside Tech-Web.")
                    enabled: !!cfg.drmInstalled && !page.isChildLocked
                    checked: !!cfg.drmEnabled
                    onClicked: page.savePatch({ "drmEnabled": checked })
                }

                SectionHeader {
                    text: page.t("Domyślne uprawnienia stron", "Default Site Permissions")
                }

                ComboBox {
                    id: geoCombo
                    label: page.t("Lokalizacja (GPS)", "Location (GPS)")
                    menu: ContextMenu {
                        MenuItem { text: page.t("Pytaj", "Ask"); onClicked: page.savePerm("geolocation", 3) }
                        MenuItem { text: page.t("Zezwalaj", "Allow"); onClicked: page.savePerm("geolocation", 1) }
                        MenuItem { text: page.t("Blokuj", "Block"); onClicked: page.savePerm("geolocation", 2) }
                    }
                }

                ComboBox {
                    id: camCombo
                    label: page.t("Kamera", "Camera")
                    menu: ContextMenu {
                        MenuItem { text: page.t("Pytaj", "Ask"); onClicked: page.savePerm("media_stream_camera", 3) }
                        MenuItem { text: page.t("Zezwalaj", "Allow"); onClicked: page.savePerm("media_stream_camera", 1) }
                        MenuItem { text: page.t("Blokuj", "Block"); onClicked: page.savePerm("media_stream_camera", 2) }
                    }
                }

                ComboBox {
                    id: micCombo
                    label: page.t("Mikrofon", "Microphone")
                    menu: ContextMenu {
                        MenuItem { text: page.t("Pytaj", "Ask"); onClicked: page.savePerm("media_stream_mic", 3) }
                        MenuItem { text: page.t("Zezwalaj", "Allow"); onClicked: page.savePerm("media_stream_mic", 1) }
                        MenuItem { text: page.t("Blokuj", "Block"); onClicked: page.savePerm("media_stream_mic", 2) }
                    }
                }

                ComboBox {
                    id: notiCombo
                    label: page.t("Powiadomienia", "Notifications")
                    menu: ContextMenu {
                        MenuItem { text: page.t("Pytaj", "Ask"); onClicked: page.savePerm("notifications", 3) }
                        MenuItem { text: page.t("Zezwalaj", "Allow"); onClicked: page.savePerm("notifications", 1) }
                        MenuItem { text: page.t("Blokuj", "Block"); onClicked: page.savePerm("notifications", 2) }
                    }
                }

                ComboBox {
                    id: clipCombo
                    label: page.t("Schowek", "Clipboard")
                    menu: ContextMenu {
                        MenuItem { text: page.t("Pytaj", "Ask"); onClicked: page.savePerm("clipboard", 3) }
                        MenuItem { text: page.t("Zezwalaj", "Allow"); onClicked: page.savePerm("clipboard", 1) }
                        MenuItem { text: page.t("Blokuj", "Block"); onClicked: page.savePerm("clipboard", 2) }
                    }
                }

                SectionHeader {
                    text: page.t("Aktualizacje", "Updates")
                }

                ComboBox {
                    id: chCombo
                    label: page.t("Kanał aktualizacji", "Update Channel")
                    menu: ContextMenu {
                        MenuItem { text: "Stable"; onClicked: page.savePatch({ "updateChannel": "stable" }) }
                        MenuItem { text: "Alpha";  onClicked: page.savePatch({ "updateChannel": "alpha" }) }
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
