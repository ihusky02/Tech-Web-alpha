// Sailfish Silica page for checking and installing SHA-256 verified GitHub Releases updates,
// switching between Stable and Alpha channels, and inspecting recent engine diagnostic logs.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: updatePage

    // === Channel State & Engine Diagnostics Helpers ===
    // Queries and toggles Stable/Alpha release channels and fetches the tail of engine_last.log.
    property string activeChannel: "stable"
    property string activeRepo: "ihusky02/Tech-Web"
    property string engineLogText: ""
    property bool showEngineLog: false

    function refreshChannel() {
        appWindow.callBackend("get_update_channel", [], function(res) {
            if (res && res.channel) {
                updatePage.activeChannel = res.channel
                updatePage.activeRepo = res.repo || "ihusky02/Tech-Web"
            }
        })
    }

    function switchChannel(ch) {
        var target = (ch === "alpha") ? "alpha" : "stable"
        updatePage.activeChannel = target
        updatePage.activeRepo = (target === "alpha") ? "ihusky02/Tech-Web-alpha" : "ihusky02/Tech-Web"
        appWindow.callBackend("set_update_channel", [target], function(res) {
            if (res && res.channel) {
                updatePage.activeChannel = res.channel
                updatePage.activeRepo = res.repo
            }
            appWindow.updateAvailable = false
            appWindow.updateIsChannelSwitch = false
            appWindow.latestNotes = ""
            appWindow.latestDownloadUrl = ""
            appWindow.updateStatusText = ""
            appWindow.checkForUpdates(true)
        })
    }

    function loadEngineLog() {
        appWindow.callBackend("get_engine_log_tail", [35], function(txt) {
            updatePage.engineLogText = txt ? String(txt) : "(brak logów)"
            updatePage.showEngineLog = true
        })
    }

    Component.onCompleted: refreshChannel()

    // === Version Info, OTA Updater & Engine Log Viewer ===
    // Displays installed version, channel switch, release notes, download/restart controls, and log output.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("updates_and_about")
            }

            DetailItem {
                label: appWindow.tr("installed_version")
                value: "v" + appWindow.appVersion
            }

            DetailItem {
                label: appWindow.tr("update_channel")
                value: updatePage.activeChannel === "alpha" ? "Alpha" : "Stable"
            }

            DetailItem {
                label: appWindow.tr("github_repo")
                value: updatePage.activeRepo
            }

            TextSwitch {
                id: alphaChannelSwitch
                text: appWindow.tr("alpha_channel_switch")
                description: updatePage.activeChannel === "alpha"
                             ? appWindow.tr("channel_desc_alpha")
                             : appWindow.tr("channel_desc_stable")
                checked: updatePage.activeChannel === "alpha"
                automaticCheck: false
                onClicked: updatePage.switchChannel(updatePage.activeChannel === "alpha" ? "stable" : "alpha")
            }

            DetailItem {
                label: appWindow.tr("license")
                value: "GPL-3.0-or-later"
            }

            SectionHeader {
                text: appWindow.tr("github_auto_update")
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.updateStatusText.length > 0
                      ? appWindow.updateStatusText
                      : appWindow.tr("update_tap_hint")
                font.pixelSize: Theme.fontSizeSmall
                color: appWindow.updateAvailable ? "#00e5ff" : Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            Label {
                visible: appWindow.latestNotes.length > 0
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.latestNotes
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontSizeExtraSmall
                color: Theme.secondaryHighlightColor
                wrapMode: Text.Wrap
            }

            BusyIndicator {
                visible: appWindow.updateChecking || appWindow.updateInstalling
                running: appWindow.updateChecking || appWindow.updateInstalling
                anchors.horizontalCenter: parent.horizontalCenter
                size: BusyIndicatorSize.Medium
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                enabled: !appWindow.updateChecking && !appWindow.updateInstalling
                text: appWindow.tr("check_for_updates")
                onClicked: appWindow.checkForUpdates(true)
            }

            Button {
                visible: appWindow.updateAvailable && appWindow.latestDownloadUrl.length > 0
                anchors.horizontalCenter: parent.horizontalCenter
                enabled: !appWindow.updateInstalling
                text: appWindow.updateIsChannelSwitch
                      ? appWindow.trFmt("switch_and_install", { ver: appWindow.latestVersion })
                      : appWindow.trFmt("download_and_install", { ver: appWindow.latestVersion })
                onClicked: appWindow.installLatestUpdate()
            }

            Button {
                visible: appWindow.updateInstalledNeedsRestart
                anchors.horizontalCenter: parent.horizontalCenter
                text: "Uruchom ponownie Tech-Web"
                onClicked: {
                    appWindow.callBackend("restart_browser_after_update", [], function() {
                        Qt.quit()
                    })
                }
            }

            SectionHeader {
                text: "Silnik przeglądarki (Chromium / Debian 13)"
            }

            DetailItem {
                label: "Wersja silnika"
                value: appWindow.engineVersion.length > 0 ? appWindow.engineVersion : (appWindow.engineInstalled ? "Chromium" : "Nie zainstalowano")
            }

            DetailItem {
                label: "Dystrybucja rootfs"
                value: appWindow.engineSuite.length > 0
                       ? ("Debian " + (appWindow.engineSuite === "trixie" ? "13 (trixie)" : appWindow.engineSuite))
                       : "—"
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.engineInstalling && appWindow.engineProgressText.length > 0
                      ? appWindow.engineProgressText
                      : (appWindow.engineUpdateStatusText.length > 0
                         ? appWindow.engineUpdateStatusText
                         : "Sprawdź poprawki bezpieczeństwa (DSA) dla silnika Chromium w rootfs.")
                font.pixelSize: Theme.fontSizeSmall
                color: (appWindow.engineNeedsMigration || appWindow.engineUpdateAvailable) ? "#00e5ff" : Theme.secondaryColor
                wrapMode: Text.Wrap
            }

            BusyIndicator {
                visible: appWindow.engineUpdateChecking || appWindow.engineInstalling
                running: appWindow.engineUpdateChecking || appWindow.engineInstalling
                anchors.horizontalCenter: parent.horizontalCenter
                size: BusyIndicatorSize.Medium
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: appWindow.engineInstalled
                enabled: !appWindow.engineUpdateChecking && !appWindow.engineInstalling
                text: "Sprawdź aktualizacje silnika"
                onClicked: {
                    appWindow.engineUpdateChecking = true
                    appWindow.engineUpdateStatusText = "Sprawdzanie repozytorium bezpieczeństwa Debiana…"
                    appWindow.callBackend("check_engine_update", [], function(res) {
                        if (res && res.ok === false) {
                            appWindow.engineUpdateChecking = false
                            appWindow.engineUpdateStatusText = res.error || "Błąd sprawdzania"
                        }
                    })
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: appWindow.engineInstalled && !appWindow.engineNeedsMigration
                enabled: !appWindow.engineInstalling && !appWindow.engineUpdateChecking
                text: appWindow.engineUpdateAvailable
                      ? ("Aktualizuj Chromium (" + appWindow.engineCandidatePkg + ")")
                      : "Zaktualizuj pakiety bezpieczeństwa Chromium"
                onClicked: {
                    appWindow.engineInstalling = true
                    appWindow.engineProgressText = "Aktualizacja pakietów bezpieczeństwa Chromium…"
                    appWindow.callBackend("update_engine", [false], function(res) {
                        if (res && res.ok === false) {
                            appWindow.engineInstalling = false
                            appWindow.engineUpdateStatusText = res.error || "Błąd aktualizacji"
                        }
                    })
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                visible: appWindow.engineInstalled && appWindow.engineNeedsMigration
                enabled: !appWindow.engineInstalling && !appWindow.engineUpdateChecking
                text: "Przejdź na Debian 13 (trixie) + nowe Chromium"
                onClicked: {
                    appWindow.engineInstalling = true
                    appWindow.engineProgressText = "Pobieranie Debian 13 (trixie) i instalacja Chromium (profile pozostają zachowane)…"
                    appWindow.callBackend("update_engine", [true], function(res) {
                        if (res && res.ok === false) {
                            appWindow.engineInstalling = false
                            appWindow.engineUpdateStatusText = res.error || "Błąd migracji"
                        }
                    })
                }
            }

            SectionHeader {
                text: "Diagnostyka silnika"
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: updatePage.showEngineLog ? "Odśwież log silnika" : "Pokaż ostatni log silnika"
                onClicked: updatePage.loadEngineLog()
            }

            Label {
                visible: updatePage.showEngineLog
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: updatePage.engineLogText
                textFormat: Text.PlainText
                font.pixelSize: Theme.fontSizeTiny
                font.family: "monospace"
                color: Theme.secondaryColor
                wrapMode: Text.WrapAnywhere
            }
        }

        VerticalScrollDecorator {}
    }
}
