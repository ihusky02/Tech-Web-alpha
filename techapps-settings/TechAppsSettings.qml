// SPDX-License-Identifier: GPL-3.0-or-later
// Unified Sailfish OS Settings hub page that discovers installed Tech-* plugins via
// techapps_backend.py and opens each app's dedicated Silica settings page.
import QtQuick 2.0
import Sailfish.Silica 1.0
import io.thp.pyotherside 1.5

Page {
    id: root

    // === Hub State & PyOtherSide Discovery ===
    // Loads the list of registered TechApps plugins on startup and whenever the page becomes active.
    allowedOrientations: Orientation.All
    property string uiLang: Qt.locale().name.slice(0, 2).toLowerCase()
    property var appsList: []
    property bool loading: true

    function t(plStr, enStr) {
        return uiLang === "pl" ? plStr : enStr
    }

    function refreshOverview() {
        py.call("techapps_backend.get_overview", [], function(res) {
            root.loading = false
            if (res && res.ok && res.apps) {
                root.appsList = res.apps
            }
        })
    }

    Python {
        id: py
        Component.onCompleted: {
            addImportPath("/usr/share/techapps-settings")
            addImportPath("/usr/share/techapps-settings/apps.d")
            importModule("techapps_backend", function() {
                root.refreshOverview()
            })
        }
    }

    onStatusChanged: {
        if (status === PageStatus.Active && !loading) {
            refreshOverview()
        }
    }

    // === Hub Layout, Hero Card & Plugin Tiles ===
    // Displays the TechApps banner and clickable cards for each installed Tech application.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: mainCol.height + Theme.paddingLarge * 2

        PullDownMenu {
            MenuItem {
                text: root.t("Odśwież listę aplikacji", "Refresh app list")
                onClicked: root.refreshOverview()
            }
        }

        Column {
            id: mainCol
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: "TechApps"
                description: root.t("Zintegrowane ustawienia aplikacji Tech", "Unified Tech Suite Settings")
            }

            // Hero Header Card with custom CPU + logic traces emblem
            Item {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                height: heroRow.height + Theme.paddingLarge

                Rectangle {
                    anchors.fill: parent
                    radius: Theme.paddingMedium
                    color: Theme.rgba(Theme.highlightBackgroundColor, 0.14)
                    border.width: 1
                    border.color: Theme.rgba("#00e5ff", 0.35)
                }

                Row {
                    id: heroRow
                    anchors {
                        left: parent.left
                        right: parent.right
                        verticalCenter: parent.verticalCenter
                        margins: Theme.paddingMedium
                    }
                    spacing: Theme.paddingMedium

                    Image {
                        width: Theme.iconSizeLarge
                        height: Theme.iconSizeLarge
                        anchors.verticalCenter: parent.verticalCenter
                        source: "/usr/share/techapps-settings/icons/techapps-hero.png"
                        smooth: true
                    }

                    Column {
                        width: parent.width - Theme.iconSizeLarge - Theme.paddingMedium
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Theme.paddingSmall / 2

                        Label {
                            width: parent.width
                            text: root.t("Centrum TechApps", "TechApps Hub")
                            font.pixelSize: Theme.fontSizeMedium
                            font.bold: true
                            color: Theme.primaryColor
                        }

                        Label {
                            width: parent.width
                            wrapMode: Text.Wrap
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.secondaryColor
                            text: root.t(
                                "Wybierz aplikację poniżej, aby skonfigurować jej ustawienia w jednym miejscu.",
                                "Select an application below to configure its dedicated settings."
                            )
                        }
                    }
                }
            }

            SectionHeader {
                text: root.t("Zainstalowane aplikacje Tech", "Installed Tech Applications")
            }

            Repeater {
                model: root.appsList

                delegate: BackgroundItem {
                    id: appTile
                    width: mainCol.width
                    height: Math.max(Theme.itemSizeLarge, tileCol.height + Theme.paddingMedium * 2)

                    onClicked: {
                        var targetUrl = modelData.pageUrl || ("file:///usr/share/techapps-settings/apps.d/" + modelData.page)
                        pageStack.push(targetUrl, {
                            "uiLang": root.uiLang
                        })
                    }

                    Rectangle {
                        x: Theme.horizontalPageMargin
                        width: parent.width - Theme.horizontalPageMargin * 2
                        height: parent.height - Theme.paddingSmall
                        anchors.verticalCenter: parent.verticalCenter
                        radius: Theme.paddingMedium
                        color: appTile.highlighted
                               ? Theme.rgba(Theme.highlightBackgroundColor, 0.28)
                               : Theme.rgba(Theme.highlightBackgroundColor, 0.10)
                        border.width: 1
                        border.color: Theme.rgba(modelData.accent || "#00e5ff", appTile.highlighted ? 0.85 : 0.32)

                        // Left accent bar
                        Rectangle {
                            width: Math.max(4, Math.round(Theme.paddingSmall / 2))
                            height: parent.height * 0.56
                            radius: width / 2
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.paddingSmall
                            anchors.verticalCenter: parent.verticalCenter
                            color: modelData.accent || "#00e5ff"
                        }

                        Image {
                            id: appIco
                            width: Theme.iconSizeMedium
                            height: Theme.iconSizeMedium
                            anchors.left: parent.left
                            anchors.leftMargin: Theme.paddingMedium + Theme.paddingSmall
                            anchors.verticalCenter: parent.verticalCenter
                            source: modelData.icon || "/usr/share/techapps-settings/icons/techapps-hero.png"
                            smooth: true
                        }

                        Column {
                            id: tileCol
                            anchors {
                                left: appIco.right
                                leftMargin: Theme.paddingMedium
                                right: chev.left
                                rightMargin: Theme.paddingSmall
                                verticalCenter: parent.verticalCenter
                            }
                            spacing: 2

                            Row {
                                width: parent.width
                                spacing: Theme.paddingSmall

                                Label {
                                    text: modelData.name
                                    font.pixelSize: Theme.fontSizeMedium
                                    font.bold: true
                                    color: appTile.highlighted ? Theme.highlightColor : Theme.primaryColor
                                }

                                Label {
                                    anchors.baseline: parent.children[0].baseline
                                    text: "v" + (modelData.version || "0.1.0")
                                    font.pixelSize: Theme.fontSizeExtraSmall
                                    color: modelData.accent || Theme.secondaryHighlightColor
                                }
                            }

                            Label {
                                width: parent.width
                                text: modelData.summary || ""
                                font.pixelSize: Theme.fontSizeExtraSmall
                                color: Theme.secondaryColor
                                truncationMode: TruncationMode.Fade
                            }
                        }

                        Image {
                            id: chev
                            anchors.right: parent.right
                            anchors.rightMargin: Theme.paddingMedium
                            anchors.verticalCenter: parent.verticalCenter
                            source: "image://theme/icon-m-right?" + (appTile.highlighted ? Theme.highlightColor : Theme.secondaryColor)
                        }
                    }
                }
            }

            Label {
                visible: !root.loading && root.appsList.length === 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                wrapMode: Text.Wrap
                color: Theme.secondaryColor
                font.pixelSize: Theme.fontSizeSmall
                text: root.t("Nie wykryto zainstalowanych aplikacji Tech.", "No installed Tech applications detected.")
            }
        }

        VerticalScrollDecorator {}
    }
}
