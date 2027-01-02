// Sailfish Silica page for creating, launching, and pinning isolated WebApps/PWAs
// powered by Tech-Web's shared Chromium engine, including App Grid .desktop shortcuts.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: webappsPage

    // === WebApp Registry State & Feedback Banner ===
    // Loads saved WebApps from techweb_backend.py and manages transient confirmation banners.
    property var webapps: []
    property string banner: ""
    property string newUa: "mobile"

    function reload() {
        appWindow.callBackend("list_webapps", [], function(res) {
            if (res) webappsPage.webapps = res
        })
    }

    function showMsg(txt) {
        banner = txt
        msgTimer.restart()
    }

    Timer {
        id: msgTimer
        interval: 3500
        onTriggered: webappsPage.banner = ""
    }

    Component.onCompleted: reload()

    // === Add WebApp Form & Saved WebApps List ===
    // Lets users register new mobile/desktop WebApps, launch them, pin App Grid icons, or delete entries.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("webapps_title")
                description: webappsPage.banner
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("webapps_hint")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            SectionHeader {
                text: appWindow.tr("add_webapp")
            }

            TextField {
                id: nameField
                width: parent.width
                label: appWindow.tr("webapp_name")
                placeholderText: "YouTube Music"
            }

            TextField {
                id: urlField
                width: parent.width
                label: appWindow.tr("webapp_url")
                placeholderText: "https://music.youtube.com"
                inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhUrlCharactersOnly
            }

            ComboBox {
                label: appWindow.tr("gfx_default_ua")
                currentIndex: webappsPage.newUa === "desktop" ? 1 : 0
                menu: ContextMenu {
                    MenuItem {
                        text: appWindow.tr("ua_mobile")
                        onClicked: webappsPage.newUa = "mobile"
                    }
                    MenuItem {
                        text: appWindow.tr("ua_desktop")
                        onClicked: webappsPage.newUa = "desktop"
                    }
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("add_webapp")
                enabled: nameField.text.trim().length > 0 && urlField.text.trim().length > 0
                onClicked: {
                    appWindow.callBackend("save_webapp", [nameField.text.trim(), urlField.text.trim(), webappsPage.newUa, "WebApp", true], function(res) {
                        if (res && res.ok) {
                            nameField.text = ""
                            urlField.text = ""
                            webappsPage.reload()
                            appWindow.dataRefreshed()
                        } else if (res && res.error) {
                            webappsPage.showMsg(res.error)
                        }
                    })
                }
            }

            SectionHeader {
                text: appWindow.tr("webapps_section")
            }

            Repeater {
                model: webappsPage.webapps
                delegate: ListItem {
                    width: parent.width
                    contentHeight: Theme.itemSizeMedium

                    onClicked: appWindow.launchBrowserOrApp(modelData.url, modelData.id, modelData.name, modelData.ua)

                    menu: ContextMenu {
                        MenuItem {
                            text: modelData.hasShortcut ? appWindow.tr("remove_from_grid") : appWindow.tr("pin_to_grid")
                            onClicked: {
                                if (modelData.hasShortcut) {
                                    appWindow.callBackend("remove_webapp_shortcut", [modelData.id], function() {
                                        webappsPage.showMsg(appWindow.tr("shortcut_removed"))
                                        webappsPage.reload()
                                    })
                                } else {
                                    appWindow.callBackend("create_webapp_shortcut", [modelData.id], function(res) {
                                        if (res && res.ok) {
                                            webappsPage.showMsg(appWindow.trFmt("shortcut_created", { name: modelData.name }))
                                            webappsPage.reload()
                                        }
                                    })
                                }
                            }
                        }
                        MenuItem {
                            text: appWindow.tr("delete_item")
                            onClicked: {
                                appWindow.callBackend("delete_webapp", [modelData.id], function() {
                                    webappsPage.reload()
                                    appWindow.dataRefreshed()
                                })
                            }
                        }
                    }

                    Column {
                        anchors {
                            left: parent.left
                            right: parent.right
                            verticalCenter: parent.verticalCenter
                            leftMargin: Theme.horizontalPageMargin
                            rightMargin: Theme.horizontalPageMargin
                        }

                        Label {
                            width: parent.width
                            text: modelData.name + (modelData.hasShortcut ? " ★" : "")
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeMedium
                            color: Theme.primaryColor
                            truncationMode: TruncationMode.Fade
                        }

                        Label {
                            width: parent.width
                            text: modelData.url + " • " + (modelData.ua || "mobile")
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.secondaryColor
                            truncationMode: TruncationMode.Fade
                        }
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
