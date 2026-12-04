pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Caelestia.Config
import qs.components
import qs.services
import qs.utils

Item {
    id: root

    width: 380
    implicitHeight: col.implicitHeight

    // Data comes from Caelestia's own Weather service, so the location and units
    // configured in shell.json (services.weatherLocation / weatherUnits) apply.
    readonly property var forecast: (Weather.forecast ?? []).slice(0, 4).map(f => ({
        day: root.dayShort(f.date),
        temp: Weather.formatTemp(f.maxTempC, true)
    }))

    function dayShort(dateStr: string): string {
        const d = new Date(`${dateStr.replace(/\//g, "-")}T12:00:00`);
        const names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
        return isNaN(d.getDay()) ? "" : names[d.getDay()];
    }

    Component.onCompleted: {
        // The shell loads the service at startup; this only matters if it has no data yet.
        if (!Weather.cc)
            Weather.reload();
    }

    layer.enabled: true
    layer.effect: MultiEffect {
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, 0.65)
        shadowVerticalOffset: 1
        shadowBlur: 0.45
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 0

        DesktopSectionHeader {
            Layout.fillWidth: true
            title: Weather.city ? `WEATHER · ${Weather.city}` : "WEATHER"
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 14

            Text {
                text: Weather.cc ? Weather.formatTemp(Weather.cc.tempC, true) : "--°"
                color: Colours.palette.m3primary
                font.family: "Rubik"
                font.pixelSize: 76
                font.weight: Font.Bold
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 4

                Text {
                    Layout.fillWidth: true
                    text: Weather.cc ? Weather.description : "Loading..."
                    color: Colours.palette.m3onSurface
                    font.family: "Rubik"
                    font.pixelSize: 19
                    elide: Text.ElideRight
                    renderType: Text.NativeRendering
                    Behavior on color { CAnim {} }
                }

                Text {
                    Layout.fillWidth: true
                    text: Weather.cc ? `Feels like ${Weather.formatTemp(Weather.cc.feelsLikeC, true)} · Humidity ${Weather.humidity} %` : "Feels like --° · Humidity -- %"
                    color: Colours.palette.m3onSurfaceVariant
                    font.family: "Rubik"
                    font.pixelSize: 14
                    wrapMode: Text.WordWrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    renderType: Text.NativeRendering
                    Behavior on color { CAnim {} }
                }
            }

            AnimatedImage {
                Layout.preferredWidth: 64
                Layout.preferredHeight: 64
                Layout.alignment: Qt.AlignVCenter

                playing: visible
                asynchronous: true
                speed: Config.general.sessionGifSpeed
                source: Paths.absolutePath(Config.paths.sessionGif)
                fillMode: AnimatedImage.PreserveAspectFit
            }
        }

        Row {
            Layout.topMargin: 12
            spacing: 34

            Repeater {
                model: root.forecast

                delegate: Column {
                    required property var modelData
                    spacing: 4

                    Text {
                        text: modelData.day
                        color: Colours.palette.m3onSurfaceVariant
                        font.family: "Rubik"
                        font.pixelSize: 13
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }

                    Text {
                        text: modelData.temp
                        color: Colours.palette.m3onSurface
                        font.family: "Rubik"
                        font.pixelSize: 16
                        font.weight: Font.Bold
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }
                }
            }
        }
    }
}
