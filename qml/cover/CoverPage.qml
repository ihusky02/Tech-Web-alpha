// Sailfish OS home-screen cover for Tech-Web, displaying engine/GPU status, update badge,
// and quick-launch cover actions for Browser search and YouTube Music.
import QtQuick 2.0
import Sailfish.Silica 1.0

CoverBackground {
    // === Cover Branding & Engine Status ===
    // Shows the Tech-Web emblem, Chromium engine readiness, active GPU mode, and update version.
    Column {
        anchors {
            left: parent.left
            right: parent.right
            verticalCenter: parent.verticalCenter
            leftMargin: Theme.paddingMedium
            rightMargin: Theme.paddingMedium
        }
        spacing: Theme.paddingSmall

        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "</>"
            font.pixelSize: Theme.fontSizeHuge
            font.bold: true
            color: "#00e5ff"
        }

        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: "Tech-Web"
            font.pixelSize: Theme.fontSizeMedium
            font.bold: true
            color: Theme.primaryColor
        }

        Label {
            anchors.horizontalCenter: parent.horizontalCenter
            text: appWindow.engineInstalled
                  ? appWindow.tr("cover_engine_ok") + " • " + (appWindow.hwProfile.effectiveMode || "auto")
                  : appWindow.tr("cover_engine_off")
            font.pixelSize: Theme.fontSizeExtraSmall
            color: appWindow.engineInstalled ? Theme.highlightColor : Theme.secondaryColor
        }

        Label {
            visible: appWindow.updateAvailable
            anchors.horizontalCenter: parent.horizontalCenter
            text: "v" + appWindow.latestVersion
            font.pixelSize: Theme.fontSizeTiny
            color: "#1de9b6"
        }
    }

    // === Quick-Launch Cover Actions ===
    // Provides one-tap cover buttons to launch the browser or YouTube Music WebApp directly.
    CoverActionList {
        CoverAction {
            iconSource: "image://theme/icon-cover-search"
            onTriggered: appWindow.launchBrowserOrApp("https://duckduckgo.com", "", "Tech-Web", "")
        }
        CoverAction {
            iconSource: "image://theme/icon-cover-play"
            onTriggered: appWindow.launchBrowserOrApp("https://music.youtube.com", "ytmusic", "YouTube Music", "mobile")
        }
    }
}
