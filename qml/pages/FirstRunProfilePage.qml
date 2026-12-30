// SPDX-License-Identifier: GPL-3.0-or-later
// Two-step first-run onboarding wizard for Tech-Web on Sailfish OS:
// Step 1 selects the default search engine; Step 2 chooses Adult or Child profile (with 6-digit Guardian PIN).
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: firstRunPage

    // === Wizard State, Engine Catalog & Submission Handlers ===
    // Tracks onboarding step, selected engine/profile, PIN validation, and backend setup calls.
    backNavigation: false
    property bool searchOnlyMode: false
    property int currentStep: 1
    property string selectedSearchEngine: appWindow.searchEngineId || "google"
    property string selectedProfile: ""
    property string pinInput: ""
    property string pinConfirm: ""
    property string errorText: ""
    property string recoveryCode: ""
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

    function engineDisplayName(eid) {
        for (var i = 0; i < enginesModel.length; i++) {
            if (enginesModel[i].id === eid) return enginesModel[i].name
        }
        return "Google"
    }

    function engineDescription(item) {
        if (!item) return ""
        if (item.desc && item.desc[appWindow.uiLang]) return item.desc[appWindow.uiLang]
        if (item.description) return item.description
        if (item.desc && item.desc.en) return item.desc.en
        return ""
    }

    function applySearchResult(res) {
        if (!res) return
        if (res.engineId || res.searchEngine) {
            appWindow.searchEngineId = String(res.engineId || res.searchEngine)
        }
        if (res.name || res.searchEngineName) {
            appWindow.searchEngineName = String(res.name || res.searchEngineName)
        }
        if (res.homeUrl || res.searchEngineHomeUrl) {
            appWindow.searchEngineHomeUrl = String(res.homeUrl || res.searchEngineHomeUrl)
        }
        appWindow.searchEngineConfigured = true
        if (res.engines && res.engines.length > 0) {
            appWindow.searchEnginesList = res.engines
        }
    }

    function saveSearchOnly() {
        busy = true
        errorText = ""
        appWindow.callBackend("set_search_engine", [selectedSearchEngine], function(res) {
            busy = false
            if (res && res.ok) {
                applySearchResult(res)
                appWindow.toastMessage(appWindow.trFmt("search_engine_saved", { name: appWindow.searchEngineName }))
                appWindow.dataRefreshed()
                pageStack.pop()
            } else {
                errorText = appWindow.tr("firstrun_err_generic")
            }
        })
    }

    function mapSetupError(res) {
        var code = (res && res.errorCode) ? String(res.errorCode) : ""
        if (code === "pin_6digits") return appWindow.tr("firstrun_pin_6digits")
        if (code === "already_configured") return appWindow.tr("firstrun_err_already")
        return appWindow.tr("firstrun_err_generic")
    }

    function finishAdult() {
        busy = true
        errorText = ""
        appWindow.callBackend("complete_initial_profile_setup", ["adult", "", selectedSearchEngine], function(res) {
            busy = false
            if (res && res.ok) {
                appWindow.parentalStatus = res
                applySearchResult(res)
                appWindow.dataRefreshed()
                pageStack.pop()
            } else {
                errorText = mapSetupError(res)
            }
        })
    }

    function finishChild() {
        var p1 = pinInput.trim()
        var p2 = pinConfirm.trim()
        if (!/^[0-9]{6}$/.test(p1)) {
            errorText = appWindow.tr("firstrun_pin_6digits")
            return
        }
        if (p1 !== p2) {
            errorText = appWindow.tr("firstrun_pin_mismatch")
            return
        }
        busy = true
        errorText = ""
        appWindow.callBackend("complete_initial_profile_setup", ["child", p1, selectedSearchEngine], function(res) {
            busy = false
            if (res && res.ok) {
                appWindow.parentalStatus = res
                applySearchResult(res)
                appWindow.dataRefreshed()
                if (res.recoveryCode) {
                    recoveryCode = res.recoveryCode
                } else {
                    pageStack.pop()
                }
            } else {
                errorText = mapSetupError(res)
            }
        })
    }

    // === Onboarding Flow Layout & Recovery Code Confirmation ===
    // Renders the one-time recovery code card, search engine picker, and Adult/Child profile setup.
    SilicaFlickable {
        id: flick
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: (firstRunPage.recoveryCode.length === 0 && firstRunPage.currentStep === 1)
                       ? appWindow.tr("firstrun_search_title")
                       : appWindow.tr("firstrun_title")
                description: (firstRunPage.recoveryCode.length > 0)
                             ? appWindow.tr("firstrun_subtitle")
                             : (firstRunPage.currentStep === 1
                                ? (firstRunPage.searchOnlyMode
                                   ? appWindow.tr("firstrun_search_only_subtitle")
                                   : appWindow.tr("firstrun_search_subtitle"))
                                : appWindow.tr("firstrun_profile_subtitle"))
            }

            // Recovery code confirmation screen after Child PIN creation
            Column {
                visible: firstRunPage.recoveryCode.length > 0
                width: parent.width
                spacing: Theme.paddingMedium

                Rectangle {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: recCol.height + Theme.paddingLarge * 2
                    radius: Theme.paddingMedium
                    color: Theme.rgba("#00e5ff", 0.14)
                    border.width: 1
                    border.color: Theme.rgba("#00e5ff", 0.6)

                    Column {
                        id: recCol
                        anchors {
                            left: parent.left
                            right: parent.right
                            verticalCenter: parent.verticalCenter
                            leftMargin: Theme.paddingMedium
                            rightMargin: Theme.paddingMedium
                        }
                        spacing: Theme.paddingSmall

                        Label {
                            width: parent.width
                            text: appWindow.tr("firstrun_recovery_title")
                            font.pixelSize: Theme.fontSizeMedium
                            font.bold: true
                            color: "#00e5ff"
                            wrapMode: Text.Wrap
                        }

                        Label {
                            width: parent.width
                            text: appWindow.tr("firstrun_recovery_desc")
                            font.pixelSize: Theme.fontSizeExtraSmall
                            color: Theme.secondaryColor
                            wrapMode: Text.Wrap
                        }

                        Label {
                            width: parent.width
                            horizontalAlignment: Text.AlignHCenter
                            text: firstRunPage.recoveryCode
                            font.pixelSize: Theme.fontSizeHuge
                            font.bold: true
                            color: Theme.primaryColor
                        }
                    }
                }

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: pageStack.pop()

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                        border.width: 1
                        border.color: Theme.rgba("#00e5ff", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: appWindow.tr("firstrun_recovery_done")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#00e5ff"
                        }
                    }
                }
            }

            // === Step 1: Search Engine Picker ===
            // Lets the user pick their default web search provider (Google listed first).
            Column {
                visible: firstRunPage.recoveryCode.length === 0 && firstRunPage.currentStep === 1
                width: parent.width
                spacing: Theme.paddingSmall

                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: appWindow.tr("firstrun_search_intro")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.secondaryColor
                    wrapMode: Text.Wrap
                }

                Item { width: 1; height: Theme.paddingSmall / 2 }

                Repeater {
                    model: firstRunPage.enginesModel
                    delegate: BackgroundItem {
                        x: Theme.horizontalPageMargin
                        width: parent.width - Theme.horizontalPageMargin * 2
                        height: engRow.height + Theme.paddingMedium * 2
                        enabled: !firstRunPage.busy
                        onClicked: {
                            firstRunPage.selectedSearchEngine = modelData.id
                            firstRunPage.errorText = ""
                        }

                        property bool isSelected: firstRunPage.selectedSearchEngine === modelData.id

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
                                id: engRow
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
                                    width: parent.width - Theme.iconSizeMedium - Theme.paddingMedium * 2 - checkLbl.width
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
                                        text: firstRunPage.engineDescription(modelData)
                                        font.pixelSize: Theme.fontSizeExtraSmall
                                        color: Theme.secondaryColor
                                        wrapMode: Text.Wrap
                                    }
                                }

                                Label {
                                    id: checkLbl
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
                    visible: firstRunPage.errorText.length > 0
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: firstRunPage.errorText
                    font.pixelSize: Theme.fontSizeSmall
                    color: "#ff6b81"
                    wrapMode: Text.Wrap
                }

                BackgroundItem {
                    enabled: !firstRunPage.busy
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: {
                        if (firstRunPage.searchOnlyMode) {
                            firstRunPage.saveSearchOnly()
                        } else {
                            firstRunPage.currentStep = 2
                            flick.contentY = 0
                        }
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                        border.width: 1
                        border.color: Theme.rgba("#00e5ff", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: firstRunPage.searchOnlyMode
                                  ? appWindow.tr("firstrun_save_search")
                                  : appWindow.tr("firstrun_next")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#00e5ff"
                        }
                    }
                }

                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: appWindow.tr("search_engine_techapps_hint")
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: Theme.secondaryHighlightColor
                    wrapMode: Text.Wrap
                }
            }

            // === Step 2: Profile & Guardian PIN Chooser ===
            // Selects Adult vs. Child mode and requires confirming a 6-digit Guardian PIN for Child mode.
            Column {
                visible: firstRunPage.recoveryCode.length === 0 && firstRunPage.currentStep === 2
                width: parent.width
                spacing: Theme.paddingMedium

                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeExtraSmall
                    enabled: !firstRunPage.busy
                    onClicked: {
                        firstRunPage.currentStep = 1
                        firstRunPage.errorText = ""
                        flick.contentY = 0
                    }

                    Label {
                        anchors.verticalCenter: parent.verticalCenter
                        text: appWindow.trFmt("firstrun_change_search", {
                            name: firstRunPage.engineDisplayName(firstRunPage.selectedSearchEngine)
                        })
                        font.pixelSize: Theme.fontSizeExtraSmall
                        color: Theme.highlightColor
                    }
                }

                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: appWindow.tr("firstrun_intro")
                    font.pixelSize: Theme.fontSizeSmall
                    color: Theme.secondaryColor
                    wrapMode: Text.Wrap
                }

                // Option 1: Adult Profile
                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: adultCol.height + Theme.paddingLarge * 2
                    enabled: !firstRunPage.busy
                    onClicked: {
                        firstRunPage.selectedProfile = "adult"
                        firstRunPage.errorText = ""
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.paddingMedium
                        color: firstRunPage.selectedProfile === "adult"
                               ? Theme.rgba("#00e5ff", 0.22)
                               : Theme.rgba(Theme.highlightBackgroundColor, 0.14)
                        border.width: firstRunPage.selectedProfile === "adult" ? 2 : 1
                        border.color: firstRunPage.selectedProfile === "adult"
                                      ? "#00e5ff"
                                      : Theme.rgba(Theme.highlightColor, 0.35)

                        Column {
                            id: adultCol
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
                                text: "👤  " + appWindow.tr("profile_adult_name")
                                font.pixelSize: Theme.fontSizeMedium
                                font.bold: true
                                color: Theme.primaryColor
                            }

                            Label {
                                width: parent.width
                                text: appWindow.tr("firstrun_adult_desc")
                                font.pixelSize: Theme.fontSizeExtraSmall
                                color: Theme.secondaryColor
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                }

                // Option 2: Child Profile (Parental Control)
                BackgroundItem {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: childCol.height + Theme.paddingLarge * 2
                    enabled: !firstRunPage.busy
                    onClicked: {
                        firstRunPage.selectedProfile = "child"
                        firstRunPage.errorText = ""
                    }

                    Rectangle {
                        anchors.fill: parent
                        radius: Theme.paddingMedium
                        color: firstRunPage.selectedProfile === "child"
                               ? Theme.rgba("#2ee59d", 0.22)
                               : Theme.rgba(Theme.highlightBackgroundColor, 0.14)
                        border.width: firstRunPage.selectedProfile === "child" ? 2 : 1
                        border.color: firstRunPage.selectedProfile === "child"
                                      ? "#2ee59d"
                                      : Theme.rgba(Theme.highlightColor, 0.35)

                        Column {
                            id: childCol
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
                                text: "🛡  " + appWindow.tr("profile_child_name")
                                font.pixelSize: Theme.fontSizeMedium
                                font.bold: true
                                color: "#2ee59d"
                            }

                            Label {
                                width: parent.width
                                text: appWindow.tr("firstrun_child_desc")
                                font.pixelSize: Theme.fontSizeExtraSmall
                                color: Theme.secondaryColor
                                wrapMode: Text.Wrap
                            }
                        }
                    }
                }

                // 6-digit Guardian PIN setup (when Child profile is selected)
                Column {
                    visible: firstRunPage.selectedProfile === "child"
                    width: parent.width
                    spacing: Theme.paddingSmall

                    SectionHeader {
                        text: appWindow.tr("firstrun_pin_header")
                    }

                    TextField {
                        id: pinField1
                        width: parent.width
                        label: appWindow.tr("firstrun_pin_label")
                        placeholderText: "••••••"
                        echoMode: TextInput.Password
                        maximumLength: 6
                        inputMethodHints: Qt.ImhDigitsOnly
                        text: firstRunPage.pinInput
                        onTextChanged: firstRunPage.pinInput = text
                    }

                    TextField {
                        id: pinField2
                        width: parent.width
                        label: appWindow.tr("firstrun_pin_confirm")
                        placeholderText: "••••••"
                        echoMode: TextInput.Password
                        maximumLength: 6
                        inputMethodHints: Qt.ImhDigitsOnly
                        text: firstRunPage.pinConfirm
                        onTextChanged: firstRunPage.pinConfirm = text
                    }
                }

                Label {
                    visible: firstRunPage.errorText.length > 0
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: firstRunPage.errorText
                    font.pixelSize: Theme.fontSizeSmall
                    color: "#ff6b81"
                    wrapMode: Text.Wrap
                }

                BackgroundItem {
                    visible: firstRunPage.selectedProfile === "adult"
                    enabled: !firstRunPage.busy
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: firstRunPage.finishAdult()

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#00e5ff", 0.30) : Theme.rgba("#00e5ff", 0.16)
                        border.width: 1
                        border.color: Theme.rgba("#00e5ff", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: appWindow.tr("firstrun_start_adult")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#00e5ff"
                        }
                    }
                }

                BackgroundItem {
                    visible: firstRunPage.selectedProfile === "child"
                    enabled: !firstRunPage.busy
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    height: Theme.itemSizeSmall
                    onClicked: firstRunPage.finishChild()

                    Rectangle {
                        anchors.fill: parent
                        radius: height / 2
                        color: parent.highlighted ? Theme.rgba("#2ee59d", 0.30) : Theme.rgba("#2ee59d", 0.16)
                        border.width: 1
                        border.color: Theme.rgba("#2ee59d", 0.65)

                        Label {
                            anchors.centerIn: parent
                            text: appWindow.tr("firstrun_start_child")
                            font.pixelSize: Theme.fontSizeSmall
                            font.bold: true
                            color: "#2ee59d"
                        }
                    }
                }

                Label {
                    x: Theme.horizontalPageMargin
                    width: parent.width - Theme.horizontalPageMargin * 2
                    text: appWindow.tr("firstrun_techapps_hint")
                    font.pixelSize: Theme.fontSizeExtraSmall
                    color: Theme.secondaryHighlightColor
                    wrapMode: Text.Wrap
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
