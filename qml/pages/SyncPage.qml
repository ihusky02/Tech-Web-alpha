// Sailfish Silica page for configuring end-to-end encrypted Google Drive appDataFolder sync
// via OAuth2 Device Flow, matching the Chrome MV3 companion extension.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: syncPage

    // === OAuth Device Flow & Sync Status State ===
    // Tracks connection status, device verification codes, and last-sync timestamps from techweb_backend.py.
    property bool connected: false
    property string lastSyncText: ""
    property string deviceUserCode: ""
    property string deviceVerifyUrl: ""
    property string statusMsg: ""
    property bool busy: false

    function reload() {
        appWindow.callBackend("get_sync_status", [], function(st) {
            if (!st) return
            syncPage.connected = !!st.connected
            syncPage.lastSyncText = st.lastSyncText || ""
            appWindow.syncConnected = !!st.connected
            appWindow.lastSyncText = st.lastSyncText || ""
            if (st.clientId && clientIdField.text.length === 0) {
                clientIdField.text = st.clientId
            }
        })
    }

    Component.onCompleted: reload()

    // === OAuth Configuration, Device Sign-In & Sync Controls ===
    // Renders Client ID/Secret inputs, Device Flow sign-in/approval buttons, and manual sync triggers.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("sync_title")
                description: syncPage.statusMsg
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("sync_desc")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            DetailItem {
                label: "Status"
                value: syncPage.connected ? appWindow.tr("sync_connected") : appWindow.tr("sync_not_connected")
            }

            DetailItem {
                visible: syncPage.lastSyncText.length > 0
                label: appWindow.tr("sync_last").split(":")[0]
                value: syncPage.lastSyncText
            }

            TextField {
                id: clientIdField
                width: parent.width
                label: appWindow.tr("client_id_label")
                placeholderText: "xxxxx.apps.googleusercontent.com"
                inputMethodHints: Qt.ImhNoAutoUppercase
            }

            TextField {
                id: clientSecretField
                width: parent.width
                echoMode: TextInput.Password
                label: appWindow.tr("client_secret_label")
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("save_config")
                enabled: clientIdField.text.trim().length > 0
                onClicked: {
                    appWindow.callBackend("save_sync_config", [clientIdField.text.trim(), clientSecretField.text.trim()], function() {
                        syncPage.statusMsg = "Saved"
                        syncPage.reload()
                    })
                }
            }

            Button {
                visible: !syncPage.connected
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("connect_google")
                enabled: !syncPage.busy && clientIdField.text.trim().length > 0
                onClicked: {
                    syncPage.busy = true
                    appWindow.callBackend("save_sync_config", [clientIdField.text.trim(), clientSecretField.text.trim()], function() {
                        appWindow.callBackend("start_google_device_auth", [], function(res) {
                            syncPage.busy = false
                            if (res && res.ok) {
                                syncPage.deviceUserCode = res.userCode || ""
                                syncPage.deviceVerifyUrl = res.verificationUrl || "https://www.google.com/device"
                                Clipboard.text = syncPage.deviceUserCode
                                syncPage.statusMsg = appWindow.trFmt("device_code_hint", {
                                    url: syncPage.deviceVerifyUrl,
                                    code: syncPage.deviceUserCode
                                })
                            } else {
                                syncPage.statusMsg = (res && res.error) ? res.error : "OAuth failed"
                            }
                        })
                    })
                }
            }

            Label {
                visible: syncPage.deviceUserCode.length > 0 && !syncPage.connected
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.trFmt("device_code_hint", {
                    url: syncPage.deviceVerifyUrl,
                    code: syncPage.deviceUserCode
                })
                font.pixelSize: Theme.fontSizeMedium
                font.bold: true
                color: "#00e5ff"
                wrapMode: Text.Wrap
            }

            Button {
                visible: syncPage.deviceUserCode.length > 0 && !syncPage.connected
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("check_approval")
                enabled: !syncPage.busy
                onClicked: {
                    syncPage.busy = true
                    appWindow.callBackend("poll_google_device_auth", [], function(res) {
                        syncPage.busy = false
                        if (res && res.ok) {
                            syncPage.deviceUserCode = ""
                            syncPage.statusMsg = appWindow.tr("sync_connected")
                            syncPage.reload()
                        } else {
                            syncPage.statusMsg = (res && res.error) ? res.error : "Pending..."
                        }
                    })
                }
            }

            Button {
                visible: syncPage.connected
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("sync_now")
                enabled: !syncPage.busy
                onClicked: {
                    syncPage.busy = true
                    appWindow.callBackend("sync_now_gdrive", [], function(res) {
                        syncPage.busy = false
                        if (res && res.ok) {
                            syncPage.statusMsg = appWindow.trFmt("sync_ok_toast", {
                                bms: res.bookmarksCount || 0,
                                pws: res.passwordsCount || 0
                            })
                            syncPage.reload()
                            appWindow.dataRefreshed()
                        } else {
                            syncPage.statusMsg = (res && res.error) ? res.error : "Sync error"
                        }
                    })
                }
            }

            Button {
                visible: syncPage.connected
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("disconnect_google")
                onClicked: {
                    appWindow.callBackend("disconnect_google_sync", [], function() {
                        syncPage.statusMsg = appWindow.tr("sync_not_connected")
                        syncPage.reload()
                    })
                }
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("chrome_ext_hint")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryHighlightColor
                wrapMode: Text.Wrap
            }
        }

        VerticalScrollDecorator {}
    }
}
