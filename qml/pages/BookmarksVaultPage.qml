// Sailfish Silica page for managing Tech-Web bookmarks and the local AES-256-GCM encrypted
// password vault, including master-password unlock/lock, login CRUD, and Chrome CSV import.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: vaultPage

    // === Bookmarks & Vault State ===
    // Loads bookmarks and vault unlock status from techweb_backend.py and manages status banners.
    property var bookmarks: []
    property var passwords: []
    property bool vaultExists: false
    property bool unlocked: false
    property string banner: ""

    function showMsg(txt) {
        banner = txt
        msgTimer.restart()
    }

    function reloadAll() {
        appWindow.callBackend("list_bookmarks", [], function(res) {
            if (res) vaultPage.bookmarks = res
        })
        appWindow.callBackend("vault_status", [], function(st) {
            if (!st) return
            vaultPage.vaultExists = !!st.exists
            vaultPage.unlocked = !!st.unlocked
            appWindow.vaultUnlocked = !!st.unlocked
            if (vaultPage.unlocked) {
                appWindow.callBackend("list_passwords", [""], function(pr) {
                    if (pr && pr.ok) vaultPage.passwords = pr.items || []
                })
            } else {
                vaultPage.passwords = []
            }
        })
    }

    Timer {
        id: msgTimer
        interval: 3500
        onTriggered: vaultPage.banner = ""
    }

    Component.onCompleted: reloadAll()

    // === Bookmarks Management Section ===
    // Provides inputs to add new bookmarks and a list with click-to-launch and delete actions.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("vault_title")
                description: vaultPage.banner
            }

            SectionHeader {
                text: appWindow.tr("add_bookmark")
            }

            TextField {
                id: bmTitle
                width: parent.width
                label: appWindow.tr("bookmark_title")
                placeholderText: "YouTube Music"
            }

            TextField {
                id: bmUrl
                width: parent.width
                label: appWindow.tr("bookmark_url")
                placeholderText: "https://music.youtube.com"
                inputMethodHints: Qt.ImhNoAutoUppercase | Qt.ImhUrlCharactersOnly
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("add_bookmark")
                enabled: bmUrl.text.trim().length > 0
                onClicked: {
                    appWindow.callBackend("add_bookmark", [bmTitle.text.trim(), bmUrl.text.trim(), "Bookmarks"], function(res) {
                        if (res && res.ok) {
                            bmTitle.text = ""
                            bmUrl.text = ""
                            vaultPage.reloadAll()
                            appWindow.dataRefreshed()
                        }
                    })
                }
            }

            Repeater {
                model: vaultPage.bookmarks
                delegate: ListItem {
                    width: parent.width
                    contentHeight: Theme.itemSizeSmall + Theme.paddingSmall

                    onClicked: appWindow.launchBrowserOrApp(modelData.url, "", modelData.title, "")

                    menu: ContextMenu {
                        MenuItem {
                            text: appWindow.tr("delete_item")
                            onClicked: {
                                appWindow.callBackend("delete_bookmark", [modelData.id], function() {
                                    vaultPage.reloadAll()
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
                            text: modelData.title || modelData.url
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeSmall
                            color: Theme.primaryColor
                            truncationMode: TruncationMode.Fade
                        }
                        Label {
                            width: parent.width
                            text: modelData.url || ""
                            textFormat: Text.PlainText
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.secondaryColor
                            truncationMode: TruncationMode.Fade
                        }
                    }
                }
            }

            // === AES-256-GCM Password Vault & Chrome CSV Import ===
            // Handles master-password unlock/create, locking, adding credentials, clipboard copy, and CSV import.
            SectionHeader {
                text: appWindow.tr("passwords_section")
            }

            Label {
                visible: !vaultPage.unlocked
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("vault_locked_hint")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            TextField {
                id: masterField
                visible: !vaultPage.unlocked
                width: parent.width
                echoMode: TextInput.Password
                label: appWindow.tr("master_password")
                placeholderText: appWindow.tr("master_password")
            }

            Button {
                visible: !vaultPage.unlocked
                anchors.horizontalCenter: parent.horizontalCenter
                text: vaultPage.vaultExists ? appWindow.tr("unlock_vault") : appWindow.tr("create_vault")
                enabled: masterField.text.length >= 4
                onClicked: {
                    appWindow.callBackend("unlock_vault", [masterField.text], function(res) {
                        if (res && res.ok) {
                            masterField.text = ""
                            vaultPage.reloadAll()
                        } else {
                            vaultPage.showMsg((res && res.error) ? res.error : "Unlock failed")
                        }
                    })
                }
            }

            // Unlocked Vault Controls
            Column {
                visible: vaultPage.unlocked
                width: parent.width
                spacing: Theme.paddingSmall

                Row {
                    anchors.horizontalCenter: parent.horizontalCenter
                    spacing: Theme.paddingMedium

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: appWindow.trFmt("vault_unlocked", { count: vaultPage.passwords.length })
                        font.pixelSize: Theme.fontSizeSmall
                        color: "#00e5ff"
                    }

                    Button {
                        text: appWindow.tr("lock_vault")
                        preferredWidth: Theme.buttonWidthSmall
                        onClicked: {
                            appWindow.callBackend("lock_vault", [], function() {
                                vaultPage.reloadAll()
                            })
                        }
                    }
                }

                TextField {
                    id: pwSite
                    width: parent.width
                    label: appWindow.tr("site_name")
                    placeholderText: "Google / GitHub"
                }

                TextField {
                    id: pwUser
                    width: parent.width
                    label: appWindow.tr("username_label")
                    inputMethodHints: Qt.ImhNoAutoUppercase
                }

                TextField {
                    id: pwSecret
                    width: parent.width
                    echoMode: TextInput.Password
                    label: appWindow.tr("password_label")
                }

                Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: appWindow.tr("add_login")
                    enabled: pwSite.text.trim().length > 0 && pwSecret.text.length > 0
                    onClicked: {
                        appWindow.callBackend("add_password", [pwSite.text.trim(), "", pwUser.text.trim(), pwSecret.text, ""], function(res) {
                            if (res && res.ok) {
                                pwSite.text = ""
                                pwUser.text = ""
                                pwSecret.text = ""
                                vaultPage.reloadAll()
                            }
                        })
                    }
                }

                TextField {
                    id: csvPathField
                    width: parent.width
                    label: appWindow.tr("import_chrome_csv")
                    placeholderText: appWindow.tr("csv_path_placeholder")
                }

                Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: appWindow.tr("import_chrome_csv")
                    enabled: csvPathField.text.trim().length > 0
                    onClicked: {
                        appWindow.callBackend("import_chrome_passwords_csv", [csvPathField.text.trim()], function(res) {
                            if (res && res.ok) {
                                vaultPage.showMsg(appWindow.trFmt("imported_logins", { count: res.imported }))
                                csvPathField.text = ""
                                vaultPage.reloadAll()
                            } else {
                                vaultPage.showMsg((res && res.error) ? res.error : "Import failed")
                            }
                        })
                    }
                }

                Button {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: appWindow.tr("export_passwords_csv")
                    enabled: vaultPage.passwords.length > 0
                    onClicked: {
                        appWindow.callBackend("export_passwords_csv", [], function(res) {
                            if (res && res.ok) {
                                vaultPage.showMsg(appWindow.trFmt("exported_logins", { count: res.exported, file: res.filename || "CSV" }))
                            } else {
                                vaultPage.showMsg((res && res.error) ? res.error : "Export failed")
                            }
                        })
                    }
                }

                Repeater {
                    model: vaultPage.passwords
                    delegate: ListItem {
                        width: parent.width
                        contentHeight: Theme.itemSizeSmall + Theme.paddingSmall

                        onClicked: {
                            Clipboard.text = modelData.password || ""
                            vaultPage.showMsg(appWindow.tr("copied_password"))
                        }

                        menu: ContextMenu {
                            MenuItem {
                                text: appWindow.tr("copy_password")
                                onClicked: {
                                    Clipboard.text = modelData.password || ""
                                    vaultPage.showMsg(appWindow.tr("copied_password"))
                                }
                            }
                            MenuItem {
                                text: appWindow.tr("delete_item")
                                onClicked: {
                                    appWindow.callBackend("delete_password", [modelData.id], function() {
                                        vaultPage.reloadAll()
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
                                text: modelData.name || modelData.url || "Login"
                                textFormat: Text.PlainText
                                font.pixelSize: Theme.fontSizeSmall
                                color: Theme.primaryColor
                                truncationMode: TruncationMode.Fade
                            }
                            Label {
                                width: parent.width
                                text: (modelData.username || "") + " • ••••••••"
                                textFormat: Text.PlainText
                                font.pixelSize: Theme.fontSizeExtraSmall
                                color: Theme.secondaryColor
                                truncationMode: TruncationMode.Fade
                            }
                        }
                    }
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
