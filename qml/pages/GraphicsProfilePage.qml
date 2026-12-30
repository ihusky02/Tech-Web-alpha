// Sailfish Silica page showing detected GPU/RAM/screen hardware and allowing users to customize
// Chromium rendering mode (Auto/EGL/Safe GLES/Software), display scale factor, and default viewport.
import QtQuick 2.0
import Sailfish.Silica 1.0

Page {
    id: gfxPage

    // === Graphics Profile Selection State ===
    // Holds user overrides for GPU mode, viewport UA, and scale factor prior to saving.
    property string chosenMode: appWindow.hwProfile.preferredMode || "auto"
    property string chosenUa: appWindow.hwProfile.defaultUa || "mobile"
    property real chosenScale: appWindow.hwProfile.scaleFactor || 2.5
    property string banner: ""

    function modeIndex(m) {
        if (m === "accelerated") return 1
        if (m === "safe_gles") return 2
        if (m === "software") return 3
        return 0
    }

    // === Detected Hardware Summary & Rendering Controls ===
    // Displays probed GPU/driver/RAM/Wayland metrics alongside controls to apply settings or reinstall the engine.
    SilicaFlickable {
        anchors.fill: parent
        contentHeight: col.height + Theme.paddingLarge * 2

        Column {
            id: col
            width: parent.width
            spacing: Theme.paddingMedium

            PageHeader {
                title: appWindow.tr("gfx_title")
                description: gfxPage.banner
            }

            SectionHeader {
                text: appWindow.tr("gfx_detected")
            }

            DetailItem {
                label: "GPU"
                value: appWindow.hwProfile.gpuModel || "Unknown"
            }

            DetailItem {
                label: "Driver"
                value: appWindow.hwProfile.driver || "Unknown"
            }

            DetailItem {
                label: "Screen"
                value: (appWindow.hwProfile.screenWidth || 0) + " × " + (appWindow.hwProfile.screenHeight || 0)
                       + " (ratio " + (appWindow.hwProfile.pixelRatio || 2.5) + ")"
            }

            DetailItem {
                label: "RAM"
                value: (appWindow.hwProfile.ramAvailMb || 0) + " / " + (appWindow.hwProfile.ramTotalMb || 0) + " MB"
            }

            DetailItem {
                label: "Wayland / UserNS"
                value: (appWindow.hwProfile.hasUserNs ? "unshare OK" : "no userns")
                       + " • " + (appWindow.hwProfile.hasVulkan ? "Vulkan" : "GLES")
            }

            Label {
                x: Theme.horizontalPageMargin
                width: parent.width - Theme.horizontalPageMargin * 2
                text: appWindow.hwProfile.hasQt5Compositor
                      ? appWindow.tr("gfx_compositor_ok")
                      : appWindow.tr("gfx_compositor_missing")
                font.pixelSize: Theme.fontSizeExtraSmall
                color: appWindow.hwProfile.hasQt5Compositor ? "#1de9b6" : Theme.highlightColor
                wrapMode: Text.Wrap
            }

            SectionHeader {
                text: appWindow.tr("gfx_mode")
            }

            ComboBox {
                label: appWindow.tr("gfx_mode")
                currentIndex: gfxPage.modeIndex(gfxPage.chosenMode)
                menu: ContextMenu {
                    MenuItem {
                        text: appWindow.tr("gfx_auto")
                        onClicked: gfxPage.chosenMode = "auto"
                    }
                    MenuItem {
                        text: appWindow.tr("gfx_accelerated")
                        onClicked: gfxPage.chosenMode = "accelerated"
                    }
                    MenuItem {
                        text: appWindow.tr("gfx_safe_gles")
                        onClicked: gfxPage.chosenMode = "safe_gles"
                    }
                    MenuItem {
                        text: appWindow.tr("gfx_software")
                        onClicked: gfxPage.chosenMode = "software"
                    }
                }
            }

            Slider {
                id: scaleSlider
                width: parent.width
                label: appWindow.tr("gfx_scale")
                minimumValue: 1.25
                maximumValue: 3.25
                stepSize: 0.25
                value: gfxPage.chosenScale
                valueText: value.toFixed(2) + "x"
                onValueChanged: gfxPage.chosenScale = value
            }

            ComboBox {
                label: appWindow.tr("gfx_default_ua")
                currentIndex: gfxPage.chosenUa === "desktop" ? 1 : 0
                menu: ContextMenu {
                    MenuItem {
                        text: appWindow.tr("ua_mobile")
                        onClicked: gfxPage.chosenUa = "mobile"
                    }
                    MenuItem {
                        text: appWindow.tr("ua_desktop")
                        onClicked: gfxPage.chosenUa = "desktop"
                    }
                }
            }

            Button {
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("gfx_save")
                onClicked: {
                    appWindow.callBackend("save_graphics_settings", [gfxPage.chosenMode, gfxPage.chosenScale, gfxPage.chosenUa], function(prof) {
                        if (prof && prof.ok) {
                            appWindow.hwProfile = prof
                            gfxPage.banner = appWindow.trFmt("gfx_saved", { mode: prof.effectiveMode })
                        }
                    })
                }
            }

            Button {
                visible: appWindow.engineInstalled && !appWindow.engineInstalling
                anchors.horizontalCenter: parent.horizontalCenter
                text: appWindow.tr("reinstall_engine")
                onClicked: {
                    appWindow.startEngineInstall(true)
                    pageStack.pop()
                }
            }
        }

        VerticalScrollDecorator {}
    }
}
