// SPDX-License-Identifier: GPL-3.0-or-later
// Sailfish Silica page for choosing Tech-Web's default web search engine, synced with
// TechApps Settings and used by the omnibox and new-tab home page.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: searchPage

    // === Search Engine Catalog & Persistence ===
    // Maintains the fallback catalog, resolves localized descriptions, and saves selected engines.
    property string banner: ""
    property bool busy: false

    readonly property var fallbackEngines: [
        { "id": "google", "name": "Google", "badge": "G", "accent": "#4285f4", "homeUrl": "https://www.google.com", "description": "Fast, comprehensive web search" },
        { "id": "duckduckgo", "name": "DuckDuckGo", "badge": "D", "accent": "#de5833", "homeUrl": "https://duckduckgo.com", "description": "Privacy-first search with no tracking" },
        { "id": "startpage", "name": "Startpage", "badge": "S", "accent": "#6573ff", "homeUrl": "https://www.startpage.com", "description": "Private Google search results without profiling" },
        { "id": "brave", "name": "Brave Search", "badge": "B", "accent": "#fb542b", "homeUrl": "https://search.brave.com", "description": "Independent search index focused on privacy" },
        { "id": "ecosia", "name": "Ecosia", "badge": "E", "accent": "#2ee59d", "homeUrl": "https://www.ecosia.org", "description": "Eco-friendly search that plants trees" },
        { "id": "qwant", "name": "Qwant", "badge": "Q", "accent": "#5c97ff", "homeUrl": "https://www.qwant.com", "description": "European privacy-respecting search engine" },
        { "id": "bing", "name": "Bing", "badge": "b", "accent": "#008373", "homeUrl": "https://www.bing.com", "description": "Microsoft web search" }
    ]

    readonly property var enginesModel: (appWindow.searchEnginesList && appWindow.searchEnginesList.length > 0)
                                        ? appWindow.searchEnginesList
                                        : fallbackEngines

    function engineDescription(item) {
        if (!item) return ""
        if (item.desc && item.desc[appWindow.uiLang]) return item.desc[appWindow.uiLang]
        if (item.description) return item.description
        if (item.desc && item.desc.en) return item.desc.en
        return ""
    }

    function selectEngine(engineId) {
        if (busy) return
        busy = true
        appWindow.callBackend("set_search_engine", [engineId], function(res) {
            busy = false
            if (res && res.ok) {
                appWindow.searchEngineId = res.engineId || engineId
                appWindow.searchEngineName = res.name || engineId
                appWindow.searchEngineHomeUrl = res.homeUrl || "https://www.google.com"
                appWindow.searchEngineConfigured = true
                if (res.engines && res.engines.length > 0) {
                    appWindow.searchEnginesList = res.engines
                }
                searchPage.banner = appWindow.trFmt("search_engine_saved", { name: appWindow.searchEngineName })
                appWindow.toastMessage(searchPage.banner)
            } else if (res && res.error) {
                searchPage.banner = String(res.error)
            }
        })
    }

    Component.onCompleted: {
        appWindow.callBackend("get_search_engine_status", [], function(res) {
            if (res && res.ok) {
                appWindow.searchEngineId = res.engineId || "google"
                appWindow.searchEngineName = res.name || "Google"
                appWindow.searchEngineHomeUrl = res.homeUrl || "https://www.google.com"
                appWindow.searchEngineConfigured = !!res.configured
                if (res.engines && res.engines.length > 0) {
                    appWindow.searchEnginesList = res.engines
                }
            }
        })
    }

    // === Interactive Search Engine List ===
    // Displays selectable provider cards with branded badges, descriptions, and active checkmarks.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingSmall

            PageHeader {
                title: appWindow.tr("search_engine_title")
                description: searchPage.banner.length > 0
                             ? searchPage.banner
                             : appWindow.tr("search_engine_subtitle")
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("search_engine_intro")
                font.pixelSize: Theme.fontSizeSmall
                color: Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            Item { width: 1; height: Theme.paddingSmall / 2 }

            Repeater {
                model: searchPage.enginesModel
                delegate: BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: row.height + Theme.paddingMedium * 2
                    enabled: !searchPage.busy
                    onClicked: searchPage.selectEngine(modelData.id)

                    property bool isSelected: appWindow.searchEngineId === modelData.id

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.paddingMedium
                        color: isSelected
                               ? Theme.rgba("#00e5ff", 0.20)
                               : Theme.rgba(Theme.highlightBackgroundColor, 0.12)
                        border.width: isSelected ? 2 : 1
                        border.color: isSelected
                                      ? "#00e5ff"
                                      : Theme.rgba(Theme.highlightColor, 0.30)

                        Row {
                            id: row
                            anchors {
                                left: parent.left
                                right: parent.right
                                verticalCenter: parent.verticalCenter
                                leftMargin: Theme.paddingMedium
                                rightMargin: Theme.paddingMedium
                            }
                            spacing: Theme.paddingMedium

                            Rectangle {
                                width: Theme.iconSizeMedium
                                height: Theme.iconSizeMedium
                                radius: width / 2
                                anchors.verticalCenter: parent.verticalCenter
                                color: Theme.rgba(modelData.accent || "#00e5ff", 0.25)
                                border.width: 1
                                border.color: Theme.rgba(modelData.accent || "#00e5ff", 0.70)

                                Label {
                                    anchors.centerIn: parent
                                    text: modelData.badge || "S"
                                    font.pixelSize: Theme.fontSizeMedium
                                    font.bold: true
                                    color: modelData.accent || "#00e5ff"
                                }
                            }

                            Column {
                                width: parent.width - Theme.iconSizeMedium - Theme.paddingMedium * 2 - markLbl.width
                                anchors.verticalCenter: parent.verticalCenter
                                spacing: 2

                                Label {
                                    width: parent.width
                                    text: modelData.name || ""
                                    font.pixelSize: Theme.fontSizeMedium
                                    font.bold: true
                                    color: isSelected ? "#00e5ff" : Theme.primaryColor
                                    truncationMode: TruncationMode.Fade
                                }

                                Label {
                                    width: parent.width
                                    text: searchPage.engineDescription(modelData)
                                    font.pixelSize: Theme.fontSizeExtraSmall
                                    color: Theme.secondaryColor
                                    wrapMode: Text.Wrap
                                }
                            }

                            Label {
                                id: markLbl
                                anchors.verticalCenter: parent.verticalCenter
                                width: Theme.iconSizeSmall
                                horizontalAlignment: Text.AlignRight
                                text: isSelected ? "✓" : ""
                                font.pixelSize: Theme.fontSizeLarge
                                font.bold: true
                                color: "#00e5ff"
                            }
                        }
                    }
                }
            }

            Item { width: 1; height: Theme.paddingSmall }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.tr("search_engine_techapps_hint")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryHighlightColor
                wrapMode: Text.Wrap
            }
        }

        VerticalScrollDecorator {}
    }
}
