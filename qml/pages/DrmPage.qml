// Sailfish Silica page for managing optional Widevine L3 DRM playback in Tech-Web,
// including Google CDM download/removal, enable toggle, and live EME/codec self-tests.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: drmPage

    // === DRM Status & Probe Signal Wiring ===
    // Tracks Widevine install/probe state and subscribes to backend drmProbeDone/dataRefreshed signals.
    property bool probing: false
    property var probeResult: null
    property string banner: ""

    function refreshDrm() {
        appWindow.callBackend("get_drm_status", [], function(st) {
            if (st && st.ok) appWindow.drmStatus = st
        })
    }

    function shortHash(h) {
        var s = String(h || "")
        if (s.length <= 16) return s
        return s.slice(0, 12) + "…" + s.slice(-8)
    }

    Connections {
        target: appWindow
        onDrmProbeDone: {
            drmPage.probing = false
            drmPage.probeResult = result
            if (result && result.ok) {
                drmPage.banner = result.widevine
                                 ? appWindow.tr("drm_probe_ok_wv")
                                 : appWindow.tr("drm_probe_no_wv")
            } else {
                drmPage.banner = (result && result.error) ? result.error : appWindow.tr("drm_probe_fail")
            }
        }
        onDataRefreshed: drmPage.refreshDrm()
    }

    Component.onCompleted: refreshDrm()
    onStatusChanged: {
        if (status === PageStatus.Active) refreshDrm()
    }

    // === Widevine Status Card, Controls & Live EME Self-Test ===
    // Displays CDM version/hash details, opt-in kill-switch, installer actions, and codec probe output.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("drm_title")
                description: drmPage.banner
            }

            // Status card
            Rectangle {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                height: statusCol.height + Theme.paddingMedium * 2
                radius: Theme.paddingMedium
                color: Theme.rgba(Theme.highlightBackgroundColor, appWindow.drmStatus.enabled ? 0.16 : 0.10)
                border.width: 1
                border.color: appWindow.drmStatus.enabled
                              ? Theme.rgba("#1de9b6", 0.55)
                              : Theme.rgba(Theme.highlightColor, 0.35)

                Column {
                    id: statusCol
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
                        text: appWindow.drmInstalling
                              ? appWindow.tr("drm_installing")
                              : (appWindow.drmStatus.installed
                                 ? (appWindow.drmStatus.enabled
                                    ? appWindow.trFmt("drm_active", { ver: appWindow.drmStatus.version || "Widevine" })
                                    : appWindow.trFmt("drm_installed_off", { ver: appWindow.drmStatus.version || "Widevine" }))
                                 : appWindow.tr("drm_not_installed"))
                        font.pixelSize: Theme.fontSizeSmall
                        font.bold: true
                        color: appWindow.drmStatus.enabled ? "#1de9b6" : Theme.primaryColor
                        wrapMode: Text.Wrap
                    }

                    Label {
                        width: parent.width
                        text: appWindow.drmStatus.installed
                              ? (appWindow.drmStatus.securityLevel + " • " + (appWindow.drmStatus.sizeMb || 0) + " MB")
                              : appWindow.tr("drm_subtitle_hint")
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: Theme.secondaryColor
                        wrapMode: Text.Wrap
                    }

                    Label {
                        visible: appWindow.drmProgressText.length > 0
                        width: parent.width
                        text: appWindow.drmProgressText
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: Theme.highlightColor
                        wrapMode: Text.Wrap
                    }

                    ProgressBar {
                        visible: appWindow.drmInstalling
                        width: parent.width
                        minimumValue: 0
                        maximumValue: 100
                        value: appWindow.drmProgressPercent
                    }
                }
            }

            // Instant opt-in / kill-switch toggle
            TextSwitch {
                id: drmToggle
                visible: !!appWindow.drmStatus.installed
                enabled: !appWindow.drmInstalling
                checked: !!appWindow.drmStatus.enabled
                text: appWindow.tr("drm_enable_switch")
                description: appWindow.tr("drm_enable_desc")
                onClicked: {
                    appWindow.callBackend("set_drm_enabled", [checked], function(st) {
                        if (st && st.ok) {
                            appWindow.drmStatus = st
                            drmPage.banner = st.enabled
                                             ? appWindow.tr("drm_enabled_toast")
                                             : appWindow.tr("drm_disabled_toast")
                        }
                    })
                }
            }

            // Action buttons
            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                enabled: !appWindow.drmInstalling && appWindow.engineInstalled
                text: appWindow.drmStatus.installed
                      ? appWindow.tr("drm_update_btn")
                      : appWindow.tr("drm_install_btn")
                onClicked: {
                    drmPage.banner = ""
                    appWindow.startDrmInstall()
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                enabled: !drmPage.probing && !appWindow.drmInstalling && appWindow.engineInstalled
                text: drmPage.probing
                      ? appWindow.tr("drm_probing")
                      : appWindow.tr("drm_probe_btn")
                onClicked: {
                    drmPage.probing = true
                    drmPage.probeResult = null
                    drmPage.banner = appWindow.tr("drm_probing")
                    appWindow.callBackend("run_drm_probe_async", [], function(res) {
                        if (res && !res.ok) {
                            drmPage.probing = false
                            drmPage.banner = res.error || appWindow.tr("drm_probe_fail")
                        }
                    })
                }
            }

            BusyIndicator {
                visible: drmPage.probing
                running: drmPage.probing
                anchors.horizontalCenter: parent.horizontalCenter
                size: BusyIndicatorSize.Small
            }

            // Live EME & MSE Probe Results
            SectionHeader {
                visible: drmPage.probeResult !== null && drmPage.probeResult.ok
                text: appWindow.tr("drm_probe_section")
            }

            DetailItem {
                visible: drmPage.probeResult !== null && drmPage.probeResult.ok
                label: "Widevine EME (CENC)"
                value: (drmPage.probeResult && drmPage.probeResult.widevineCenc) ? "OK (L3 Sandboxed)" : "OFF"
            }

            DetailItem {
                visible: drmPage.probeResult !== null && drmPage.probeResult.ok
                label: "Widevine EME (CBCS)"
                value: (drmPage.probeResult && drmPage.probeResult.widevineCbcs) ? "OK" : "OFF"
            }

            DetailItem {
                visible: drmPage.probeResult !== null && drmPage.probeResult.ok
                label: "ClearKey EME"
                value: (drmPage.probeResult && drmPage.probeResult.clearKey) ? "OK" : "OFF"
            }

            DetailItem {
                visible: drmPage.probeResult !== null && drmPage.probeResult.ok
                label: "H.264 / AAC / VP9 / AV1"
                value: {
                    if (!drmPage.probeResult || !drmPage.probeResult.mse) return "-"
                    var m = drmPage.probeResult.mse
                    var parts = []
                    parts.push(m['video/mp4; codecs="avc1.640028"'] ? "H.264 ✓" : "H.264 ✗")
                    parts.push(m['audio/mp4; codecs="mp4a.40.2"'] ? "AAC ✓" : "AAC ✗")
                    parts.push(m['video/webm; codecs="vp9"'] ? "VP9 ✓" : "VP9 ✗")
                    parts.push(m['video/webm; codecs="av01.0.04M.08"'] ? "AV1 ✓" : "AV1 ✗")
                    return parts.join(" • ")
                }
            }

            // Security & Verification details
            SectionHeader {
                text: appWindow.tr("drm_security_section")
            }

            DetailItem {
                visible: !!appWindow.drmStatus.installed
                label: "Widevine CDM"
                value: (appWindow.drmStatus.version || "-") + " (" + (appWindow.drmStatus.arch || "linux_arm64") + ")"
            }

            DetailItem {
                visible: !!appWindow.drmStatus.installed && (appWindow.drmStatus.chromeVersion || "").length > 0
                label: "Google Chrome"
                value: appWindow.drmStatus.chromeVersion || ""
            }

            DetailItem {
                visible: !!appWindow.drmStatus.installed && (appWindow.drmStatus.cdmSha256 || "").length > 0
                label: "CDM SHA-256"
                value: drmPage.shortHash(appWindow.drmStatus.cdmSha256)
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("drm_security_note")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            Button {
                visible: !!appWindow.drmStatus.installed && !appWindow.drmInstalling
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("drm_remove_btn")
                onClicked: {
                    appWindow.callBackend("uninstall_widevine_drm", [], function(st) {
                        if (st && st.ok) {
                            appWindow.drmStatus = st
                            drmPage.probeResult = null
                            drmPage.banner = appWindow.tr("drm_removed_toast")
                        }
                    })
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
