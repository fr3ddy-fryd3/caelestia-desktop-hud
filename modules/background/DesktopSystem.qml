pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.components
import qs.services

Item {
    id: root

    width: 430
    implicitHeight: col.implicitHeight

    property real cpuPct: 0
    property real ramPct: 0
    property string ramText: "-- / -- GB"
    property real diskPct: 0
    property real tempC: 0
    property string netDown: "0 KB/s"
    property string netUp: "0 KB/s"
    property string uptimeText: "Uptime --"

    Process {
        id: metricsProc
        command: ["python3", `${Quickshell.shellDir}/scripts/sys_metrics.py`]
        stdout: StdioCollector {
            onStreamFinished: {
                try {
                    const m = JSON.parse(text);
                    root.cpuPct = m.cpu ?? 0;
                    root.ramPct = m.ram_pct ?? 0;
                    root.ramText = m.ram_text ?? "--";
                    root.diskPct = m.disk ?? 0;
                    root.tempC = m.temp ?? 0;
                    root.netDown = m.down ?? "0 KB/s";
                    root.netUp = m.up ?? "0 KB/s";
                    root.uptimeText = m.uptime ?? "";
                } catch (e) {}
            }
        }
    }

    Timer {
        interval: 2000
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!metricsProc.running) metricsProc.running = true;
        }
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
            title: "SYSTEM"
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 11

            Repeater {
                model: [
                    { label: "CPU",    pct: root.cpuPct / 100.0,  val: `${root.cpuPct} %` },
                    { label: "RAM",    pct: root.ramPct / 100.0,  val: root.ramText },
                    { label: "Disk", pct: root.diskPct / 100.0, val: `${root.diskPct} %` },
                    { label: "Temp",  pct: Math.min(1.0, root.tempC / 100.0), val: `${root.tempC} °C` }
                ]

                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 10

                    Text {
                        Layout.preferredWidth: 60
                        text: modelData.label
                        color: Colours.palette.m3onSurfaceVariant
                        font.family: "Rubik"
                        font.pixelSize: 13
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }

                    Rectangle {
                        Layout.fillWidth: true
                        height: 5
                        radius: 2.5
                        color: Qt.rgba(Colours.palette.m3onSurface.r, Colours.palette.m3onSurface.g, Colours.palette.m3onSurface.b, 0.18)

                        Rectangle {
                            width: parent.width * Math.max(0, Math.min(1, modelData.pct))
                            height: parent.height
                            radius: 2.5
                            color: Colours.palette.m3primary
                            Behavior on color { CAnim {} }
                        }
                    }

                    Text {
                        Layout.preferredWidth: 84
                        horizontalAlignment: Text.AlignRight
                        text: modelData.val
                        color: Colours.palette.m3onSurface
                        font.family: "Rubik"
                        font.pixelSize: 13
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }
                }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 14

            Text {
                text: `↓ ${root.netDown}`
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 13
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }

            Item { Layout.fillWidth: true }

            Text {
                text: `↑ ${root.netUp}`
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 13
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }

            Item { Layout.fillWidth: true }

            Text {
                text: root.uptimeText
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 13
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }
        }
    }
}
