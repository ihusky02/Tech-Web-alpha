// Sailfish Silica page for configuring default website privacy and sensor policies
// (GPS location, camera, microphone, motion/light sensors, notifications, and clipboard).
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: permPage

    // === Permission Policy State & Loader ===
    // Loads numeric Chromium content-setting defaults (1=Allow, 2=Block, 3=Ask) from techweb_backend.py.
    property int geoVal: 3
    property int camVal: 3
    property int micVal: 3
    property int senVal: 2
    property int notifVal: 2
    property int clipVal: 3
    property string banner: ""

    function valToAskIdx(v) {
        if (v === 2) return 1
        if (v === 1) return 2
        return 0 // 3 = Ask
    }

    function loadPerms() {
        appWindow.callBackend("get_site_permissions", [], function(res) {
            if (res && res.ok && res.permissions) {
                var p = res.permissions
                geoVal = p.geolocation || 3
                camVal = p.media_stream_camera || 3
                micVal = p.media_stream_mic || 3
                senVal = p.sensors || 2
                notifVal = p.notifications || 2
                clipVal = p.clipboard || 3
            }
        })
    }

    Component.onCompleted: loadPerms()

    // === Site Policy Selectors & Reset Actions ===
    // Renders per-permission ComboBoxes plus buttons to persist defaults or clear per-site overrides.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("perm_title")
                description: permPage.banner
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("perm_desc")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            SectionHeader {
                text: appWindow.tr("perm_sensors_section")
            }

            ComboBox {
                label: appWindow.tr("perm_location")
                currentIndex: permPage.valToAskIdx(permPage.geoVal)
                menu: ContextMenu {
                    MenuItem { text: appWindow.tr("perm_ask"); onClicked: permPage.geoVal = 3 }
                    MenuItem { text: appWindow.tr("perm_block"); onClicked: permPage.geoVal = 2 }
                    MenuItem { text: appWindow.tr("perm_allow"); onClicked: permPage.geoVal = 1 }
                }
            }

            ComboBox {
                label: appWindow.tr("perm_camera")
                currentIndex: permPage.valToAskIdx(permPage.camVal)
                menu: ContextMenu {
                    MenuItem { text: appWindow.tr("perm_ask"); onClicked: permPage.camVal = 3 }
                    MenuItem { text: appWindow.tr("perm_block"); onClicked: permPage.camVal = 2 }
                    MenuItem { text: appWindow.tr("perm_allow"); onClicked: permPage.camVal = 1 }
                }
            }

            ComboBox {
                label: appWindow.tr("perm_mic")
                currentIndex: permPage.valToAskIdx(permPage.micVal)
                menu: ContextMenu {
                    MenuItem { text: appWindow.tr("perm_ask"); onClicked: permPage.micVal = 3 }
                    MenuItem { text: appWindow.tr("perm_block"); onClicked: permPage.micVal = 2 }
                    MenuItem { text: appWindow.tr("perm_allow"); onClicked: permPage.micVal = 1 }
                }
            }

            ComboBox {
                label: appWindow.tr("perm_motion_sensors")
                currentIndex: permPage.senVal === 1 ? 1 : 0
                menu: ContextMenu {
                    MenuItem { text: appWindow.tr("perm_block"); onClicked: permPage.senVal = 2 }
                    MenuItem { text: appWindow.tr("perm_allow"); onClicked: permPage.senVal = 1 }
                }
            }

            ComboBox {
                label: appWindow.tr("perm_notifications")
                currentIndex: permPage.valToAskIdx(permPage.notifVal)
                menu: ContextMenu {
                    MenuItem { text: appWindow.tr("perm_ask"); onClicked: permPage.notifVal = 3 }
                    MenuItem { text: appWindow.tr("perm_block"); onClicked: permPage.notifVal = 2 }
                    MenuItem { text: appWindow.tr("perm_allow"); onClicked: permPage.notifVal = 1 }
                }
            }

            ComboBox {
                label: appWindow.tr("perm_clipboard")
                currentIndex: permPage.valToAskIdx(permPage.clipVal)
                menu: ContextMenu {
                    MenuItem { text: appWindow.tr("perm_ask"); onClicked: permPage.clipVal = 3 }
                    MenuItem { text: appWindow.tr("perm_block"); onClicked: permPage.clipVal = 2 }
                    MenuItem { text: appWindow.tr("perm_allow"); onClicked: permPage.clipVal = 1 }
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("perm_save")
                onClicked: {
                    appWindow.callBackend("save_site_permissions", [
                        permPage.geoVal,
                        permPage.camVal,
                        permPage.micVal,
                        permPage.senVal,
                        permPage.notifVal,
                        permPage.clipVal
                    ], function(res) {
                        if (res && res.ok) {
                            permPage.banner = appWindow.tr("perm_saved_toast")
                        }
                    })
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("perm_reset_sites")
                onClicked: {
                    appWindow.callBackend("clear_site_permission_overrides", [], function(res) {
                        if (res && res.ok) {
                            permPage.banner = appWindow.tr("perm_reset_toast")
                        }
                    })
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
