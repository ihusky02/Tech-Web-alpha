// SPDX-License-Identifier: GPL-3.0-or-later
// Guardian audit log viewer embedded under Sailfish OS Settings -> TechApps -> Tech-Web,
// showing Child-profile browsing visits, failed PIN/bypass attempts, and SHA-256 tamper status.
import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5

Page {
    id: auditPage

    // === Audit Report State, Formatting & PyOtherSide Loader ===
    // Holds filtered security/visit records, formats badges and timestamps, and queries techweb_settings_helper.py.
    allowedOrientations: Orientation.All
    property string uiLang: Qt.locale().name.slice(0, 2).toLowerCase()
    property string guardianPin: ""
    property string activeFilter: "bypass" // bypass | visits | blocked | all
    property bool loading: true
    property string errorText: ""
    property var summary: ({
        failedPinCount: 0,
        lockoutCount: 0,
        bypassCount: 0,
        pinSuccessCount: 0,
        totalVisits: 0,
        blockedVisits: 0,
        unreadBypassBeforeReview: 0
    })
    property var integrity: ({ ok: true, tamperDetected: false })
    property var securityEvents: []
    property var visits: []
    property var topDomains: []

    function t(plStr, enStr) {
        return uiLang === "pl" ? plStr : enStr
    }

    function fmtTs(epochSec) {
        if (!epochSec) return "-"
        var d = new Date(Number(epochSec) * 1000)
        var pad = function(n) { return n < 10 ? ("0" + n) : String(n) }
        return pad(d.getDate()) + "." + pad(d.getMonth() + 1) + "." + d.getFullYear()
               + " " + pad(d.getHours()) + ":" + pad(d.getMinutes()) + ":" + pad(d.getSeconds())
    }

    function eventBadge(evType) {
        if (evType === "pin_failed") return t("❌ Błędny PIN", "❌ Wrong PIN")
        if (evType === "pin_lockout") return t("⏱ Blokada PIN", "⏱ PIN Lockout")
        if (evType === "bypass_attempt") return t("🚫 Próba obejścia", "🚫 Bypass Attempt")
        if (evType === "tamper_detected") return t("⚠ Ingerencja w pliki!", "⚠ File Tamper!")
        if (evType === "pin_success") return t("✅ Poprawny PIN", "✅ Valid PIN")
        if (evType === "profile_switch") return t("🔄 Zmiana profilu", "🔄 Profile Switch")
        if (evType === "pin_changed") return t("🔑 Zmiana PIN-u", "🔑 PIN Changed")
        if (evType === "recovery_used") return t("🆘 Kod odzyskiwania", "🆘 Recovery Used")
        if (evType === "logs_cleared") return t("🧹 Wyczyszczono logi", "🧹 Logs Cleared")
        return evType
    }

    function eventColor(evType) {
        if (evType === "pin_failed" || evType === "pin_lockout" || evType === "bypass_attempt" || evType === "tamper_detected") {
            return "#ff6b81"
        }
        if (evType === "pin_success" || evType === "profile_switch") {
            return "#2ee59d"
        }
        return Theme.highlightColor
    }

    function contextLabel(ctx) {
        if (ctx === "switch_to_adult" || ctx === "techapps_switch_profile" || ctx === "compositor_switch_to_adult") {
            return t("Próba przełączenia na profil Dorosły", "Attempt to switch to Adult profile")
        }
        if (ctx === "techapps_guardian_unlock") {
            return t("Wejście do strefy opiekuna (TechApps)", "Guardian zone unlock (TechApps)")
        }
        if (ctx === "compositor_open_settings") {
            return t("Próba otwarcia Opcji z przeglądarki", "Attempt to open Settings from browser")
        }
        if (ctx === "internal_page") {
            return t("Próba otwarcia strony wewnętrznej (chrome://)", "Attempt to open internal page (chrome://)")
        }
        if (ctx === "techapps_save_settings") {
            return t("Próba zmiany ustawień w trybie Dziecka", "Attempt to change settings in Child mode")
        }
        return ctx || "-"
    }

    function loadReport(filterName) {
        activeFilter = filterName || activeFilter
        loading = true
        errorText = ""
        py.call("techweb_settings_helper.get_audit_report", [guardianPin, activeFilter, 150, true], function(res) {
            loading = false
            if (res && res.ok) {
                summary = res.summary || summary
                integrity = res.integrity || integrity
                securityEvents = res.securityEvents || []
                visits = res.visits || []
                topDomains = res.topDomains || []
            } else {
                var code = (res && (res.errorCode || res.error)) ? String(res.errorCode || res.error) : ""
                if (code === "wrong_pin" || code === "pin_locked") {
                    errorText = auditPage.t("Wymagany poprawny 6-cyfrowy PIN opiekuna.", "Valid 6-digit Guardian PIN required.")
                } else {
                    errorText = auditPage.t("Błąd odczytu logów.", "Failed to load audit log.")
                }
            }
        })
    }

    RemorsePopup { id: clearRemorse }

    Python {
        id: py
        Component.onCompleted: {
            addImportPath("/usr/share/techapps-settings/apps.d")
            importModule("techweb_settings_helper", function() {
                py.call("techweb_settings_helper.get_system_language", [], function(lang) {
                    if (lang && String(lang).length >= 2) {
                        auditPage.uiLang = String(lang).slice(0, 2).toLowerCase()
                    }
                    auditPage.loadReport(auditPage.activeFilter)
                })
            })
        }
    }

    // === Integrity Banner, Filter Chips & Event/Visit Feeds ===
    // Displays tamper warnings, summary counters, filter tabs, top domains, security events, and visited URLs.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        PullDownMenu {
            MenuItem {
                text: auditPage.t("Odśwież dziennik", "Refresh log")
                onClicked: auditPage.loadReport(auditPage.activeFilter)
            }
            MenuItem {
                text: auditPage.t("Wyczyść dziennik", "Clear audit log")
                onClicked: {
                    clearRemorse.execute(auditPage.t("Czyszczenie dziennika...", "Clearing audit log..."), function() {
                        py.call("techweb_settings_helper.clear_audit_logs", [auditPage.guardianPin], function(res) {
                            if (res && res.ok) auditPage.loadReport(auditPage.activeFilter)
                        })
                    })
                }
            }
        }

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: auditPage.t("Dziennik aktywności", "Activity & Security Log")
                description: auditPage.t("Profil Dziecko • Podgląd opiekuna", "Child Profile • Guardian View")
            }

            // Tamper warning banner
            Rectangle {
                visible: !!auditPage.integrity.tamperDetected
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                height: tamperLbl.height + Theme.paddingMedium * 2
                radius: Theme.paddingSmall
                color: Theme.rgba("#ff3b30", 0.25)
                border.width: 1
                border.color: "#ff6b81"

                Label {
                    id: tamperLbl
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        margins: Theme.paddingMedium
                    }
                    text: auditPage.t(
                        "⚠ WYKRYTO INGERENCJĘ W PLIKI POLITYKI LUB LOGI! Ktoś próbował ręcznie zmienić lub usunąć wpisy.",
                        "⚠ TAMPER DETECTED IN POLICY OR AUDIT LOGS! Someone tried to manually edit or delete records."
                    )
                    font.pixelSize: Theme.fontSizeSmall
                    font.bold: true
                    color: "#ff8a9b"
                    wrapMode: Text.Wrap
                }
            }

            // Security & Activity summary counters
            DetailItem {
                label: auditPage.t("Nieudane próby PIN-u", "Failed PIN attempts")
                value: String(auditPage.summary.failedPinCount || 0)
                       + ((auditPage.summary.lockoutCount || 0) > 0
                          ? (" (" + auditPage.t("blokad: ", "lockouts: ") + auditPage.summary.lockoutCount + ")")
                          : "")
            }

            DetailItem {
                label: auditPage.t("Próby obejścia blokady", "Bypass attempts")
                value: String(auditPage.summary.bypassCount || 0)
            }

            DetailItem {
                label: auditPage.t("Zapisane wizyty (profil Dziecko)", "Recorded visits (Child profile)")
                value: String(auditPage.summary.totalVisits || 0)
                       + ((auditPage.summary.blockedVisits || 0) > 0
                          ? (" (" + auditPage.t("zablok.: ", "blocked: ") + auditPage.summary.blockedVisits + ")")
                          : "")
            }

            DetailItem {
                label: auditPage.t("Integralność bazy logów", "Audit log integrity")
                value: auditPage.integrity.tamperDetected
                       ? auditPage.t("NARUSZONA ⚠", "COMPROMISED ⚠")
                       : auditPage.t("Zweryfikowana (SHA-256 OK)", "Verified (SHA-256 OK)")
            }

            // Filter selector row
            Row {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                spacing: Theme.paddingSmall

                Repeater {
                    model: [
                        { id: "bypass",  pl: "PIN / Obejścia", en: "PIN / Bypass" },
                        { id: "visits",  pl: "Odwiedzone",     en: "Visited" },
                        { id: "blocked", pl: "Zablokowane",    en: "Blocked" },
                        { id: "all",     pl: "Wszystkie",      en: "All" }
                    ]
                    delegate: BackgroundItem {
                        width: (parent.width - Theme.paddingSmall * 3) / 4
                        height: Theme.itemSizeExtraSmall
                        onClicked: auditPage.loadReport(modelData.id)

                        Rectangle {
                            anchors.fill: parent
                            radius: height / 2
                            color: auditPage.activeFilter === modelData.id
                                   ? Theme.rgba("#00e5ff", 0.28)
                                   : Theme.rgba(Theme.highlightBackgroundColor, 0.14)
                            border.width: 1
                            border.color: auditPage.activeFilter === modelData.id
                                          ? "#00e5ff"
                                          : Theme.rgba(Theme.highlightColor, 0.3)

                            Label {
                                anchors.centerIn: parent
                                width: parent.width - 8
                                horizontalAlignment: Text.AlignHCenter
                                elide: Text.ElideRight
                                text: auditPage.t(modelData.pl, modelData.en)
                                font.pixelSize: Theme.fontSizeTiny
                                font.bold: auditPage.activeFilter === modelData.id
                                color: auditPage.activeFilter === modelData.id ? "#00e5ff" : Theme.primaryColor
                            }
                        }
                    }
                }
            }

            BusyIndicator {
                visible: auditPage.loading
                running: auditPage.loading
                anchors.horizontalCenter: parent.horizontalCenter
                size: BusyIndicatorSize.Small
            }

            Label {
                visible: auditPage.errorText.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: auditPage.errorText
                color: "#ff6b81"
                font.pixelSize: Theme.fontSizeSmall
                wrapMode: Text.Wrap
            }

            // Top domains summary (when viewing visits or all)
            SectionHeader {
                visible: (auditPage.activeFilter === "visits" || auditPage.activeFilter === "all") && auditPage.topDomains.length > 0
                text: auditPage.t("Najczęściej odwiedzane domeny", "Most Visited Domains")
            }

            Flow {
                visible: (auditPage.activeFilter === "visits" || auditPage.activeFilter === "all") && auditPage.topDomains.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                spacing: Theme.paddingSmall

                Repeater {
                    model: auditPage.topDomains
                    delegate: Rectangle {
                        height: Theme.itemSizeExtraSmall * 0.78
                        width: Math.min(parent.width, domLbl.implicitWidth + Theme.paddingLarge)
                        radius: height / 2
                        color: Theme.rgba(Theme.highlightBackgroundColor, 0.16)
                        border.width: 1
                        border.color: Theme.rgba(Theme.highlightColor, 0.3)

                        Label {
                            id: domLbl
                            anchors.centerIn: parent
                            text: (modelData.domain || "-") + " (" + modelData.cnt + ")"
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.primaryColor
                        }
                    }
                }
            }

            // Security / PIN / Bypass events section
            SectionHeader {
                visible: auditPage.activeFilter === "bypass" || auditPage.activeFilter === "all"
                text: auditPage.t("Zdarzenia PIN i próby obejścia", "PIN & Bypass Events")
            }

            Label {
                visible: (auditPage.activeFilter === "bypass" || auditPage.activeFilter === "all") && !auditPage.loading && auditPage.securityEvents.length === 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: auditPage.t("Brak zarejestrowanych prób obejścia.", "No bypass or PIN events recorded.")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.secondaryColor
            }

            Repeater {
                model: (auditPage.activeFilter === "bypass" || auditPage.activeFilter === "all") ? auditPage.securityEvents : []
                delegate: Rectangle {
                    x: Theme.horizontalPageMargin
                    width: col.width - Theme.horizontalPageMargin * 2
                    height: evCol.height + Theme.paddingMedium * 1.5
                    radius: Theme.paddingMedium
                    color: Theme.rgba(Theme.highlightBackgroundColor, 0.12)
                    border.width: 1
                    border.color: Theme.rgba(auditPage.eventColor(modelData.event_type), 0.45)

                    Column {
                        id: evCol
                        anchors {
                            left: parent.left
                            right: parent.right
                            verticalCenter: parent.verticalCenter
                            leftMargin: Theme.paddingMedium
                            rightMargin: Theme.paddingMedium
                        }
                        spacing: 2

                        Row {
                            width: parent.width
                            Label {
                                width: parent.width * 0.56
                                text: auditPage.eventBadge(modelData.event_type)
                                      + ((modelData.attempt_num || 0) > 0 ? (" #" + modelData.attempt_num) : "")
                                font.pixelSize: Theme.fontSizeExtraSmall
                                font.bold: true
                                color: auditPage.eventColor(modelData.event_type)
                                elide: Text.ElideRight
                            }
                            Label {
                                width: parent.width * 0.44
                                horizontalAlignment: Text.AlignRight
                                text: auditPage.fmtTs(modelData.ts)
                                font.pixelSize: Theme.fontSizeTiny
                                color: Theme.secondaryColor
                            }
                        }

                        Label {
                            width: parent.width
                            text: auditPage.contextLabel(modelData.context)
                                  + (modelData.details ? (" • " + modelData.details) : "")
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeTiny
                            color: Theme.secondaryColor
                            wrapMode: Text.Wrap
                        }
                    }
                }
            }

            // Visited pages section
            SectionHeader {
                visible: auditPage.activeFilter === "visits" || auditPage.activeFilter === "blocked" || auditPage.activeFilter === "all"
                text: auditPage.activeFilter === "blocked"
                      ? auditPage.t("Zablokowane strony", "Blocked Pages")
                      : auditPage.t("Odwiedzone strony (profil Dziecko)", "Visited Pages (Child Profile)")
            }

            Label {
                visible: (auditPage.activeFilter === "visits" || auditPage.activeFilter === "blocked" || auditPage.activeFilter === "all")
                         && !auditPage.loading && auditPage.visits.length === 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: auditPage.t("Brak zapisanych wizyt w tym filtrze.", "No visits recorded in this filter.")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.secondaryColor
            }

            Repeater {
                model: (auditPage.activeFilter === "visits" || auditPage.activeFilter === "blocked" || auditPage.activeFilter === "all") ? auditPage.visits : []
                delegate: Rectangle {
                    x: Theme.horizontalPageMargin
                    width: col.width - Theme.horizontalPageMargin * 2
                    height: vCol.height + Theme.paddingMedium * 1.4
                    radius: Theme.paddingMedium
                    color: Theme.rgba(Theme.highlightBackgroundColor, 0.10)
                    border.width: 1
                    border.color: modelData.status === "blocked"
                                  ? Theme.rgba("#ff6b81", 0.55)
                                  : Theme.rgba(Theme.highlightColor, 0.25)

                    Column {
                        id: vCol
                        anchors {
                            left: parent.left
                            right: parent.right
                            verticalCenter: parent.verticalCenter
                            leftMargin: Theme.paddingMedium
                            rightMargin: Theme.paddingMedium
                        }
                        spacing: 2

                        Row {
                            width: parent.width
                            Label {
                                width: parent.width * 0.58
                                text: (modelData.status === "blocked" ? "🚫 " : "🌐 ") + (modelData.domain || "-")
                                textFormat: Text.PlainText
                                font.pixelSize: Theme.fontSizeExtraSmall
                                font.bold: true
                                color: modelData.status === "blocked" ? "#ff6b81" : Theme.primaryColor
                                elide: Text.ElideRight
                            }
                            Label {
                                width: parent.width * 0.42
                                horizontalAlignment: Text.AlignRight
                                text: auditPage.fmtTs(modelData.ts)
                                font.pixelSize: Theme.fontSizeTiny
                                color: Theme.secondaryColor
                            }
                        }

                        Label {
                            visible: (modelData.title || "").length > 0
                            width: parent.width
                            text: modelData.title || ""
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeTiny
                            color: Theme.highlightColor
                            elide: Text.ElideRight
                        }

                        Label {
                            width: parent.width
                            text: (modelData.url || "") + (modelData.reason ? (" [" + modelData.reason + "]") : "")
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeTiny
                            color: Theme.secondaryColor
                            elide: Text.ElideRight
                        }
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
