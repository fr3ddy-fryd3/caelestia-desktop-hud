pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Caelestia.Config
import qs.components
import qs.services
import qs.utils

Item {
    id: root

    width: 560
    implicitHeight: col.implicitHeight

    readonly property string cacheJsonPath: `${Paths.cache}/gitlab_activity.json`
    property var glData: null
    property bool hasData: glData !== null

    function relativeTime(isoStr: string): string {
        if (!isoStr) return "";
        const ts = Date.parse(isoStr);
        if (isNaN(ts)) return "";
        const diffSec = Math.max(0, Math.floor((Date.now() - ts) / 1000));
        if (diffSec < 60) return "now";
        const mins = Math.floor(diffSec / 60);
        if (mins < 60) return `${mins} min`;
        const hrs = Math.floor(mins / 60);
        if (hrs < 24) return `${hrs} h`;
        const days = Math.floor(hrs / 24);
        if (days < 30) return `${days} d`;
        return `${Math.floor(days / 30)} mo`;
    }

    function levelColor(lvl: int): color {
        const p = Colours.palette.m3primary;
        switch (lvl) {
            case 1:  return Qt.rgba(p.r, p.g, p.b, 0.32);
            case 2:  return Qt.rgba(p.r, p.g, p.b, 0.62);
            case 3:
            case 4:  return p;
            default: return Qt.rgba(Colours.palette.m3onSurface.r, Colours.palette.m3onSurface.g, Colours.palette.m3onSurface.b, 0.12);
        }
    }

    FileView {
        id: cacheFile
        path: root.cacheJsonPath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                root.glData = JSON.parse(text());
            } catch (e) {}
        }
    }

    Process {
        id: fetchProc
        command: ["python3", `${Quickshell.shellDir}/scripts/gitlab_hud.py`, "activity"]
        onExited: code => {
            if (code === 0) cacheFile.reload();
        }
    }

    Timer {
        interval: 600000 // 10 min (the script skips the fetch if the cache is fresher)
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            if (!fetchProc.running) fetchProc.running = true;
        }
    }

    layer.enabled: true
    layer.effect: MultiEffect {
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, 0.65)
        shadowVerticalOffset: 1
        shadowBlur: 0.45
    }

    // Clicking the header opens the GitLab profile.
    MouseArea {
        x: col.x
        y: col.y
        width: col.width
        height: header.height
        enabled: (root.glData?.profile?.web_url ?? "") !== ""
        cursorShape: Qt.PointingHandCursor
        onClicked: Qt.openUrlExternally(root.glData.profile.web_url)
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 0

        DesktopSectionHeader {
            id: header
            Layout.fillWidth: true
            title: root.glData?.profile?.login ? `GITLAB · @${root.glData.profile.login}` : "GITLAB"
        }

        // Heatmap on the left, stats on the right
        RowLayout {
            Layout.fillWidth: true
            spacing: 22
            visible: root.hasData

            // Heatmap: 16 columns x 7 rows, 16px cells, 4px radius, 20px pitch (spacing 4)
            Row {
                spacing: 4

                Repeater {
                    model: root.glData?.weeks ?? []

                    delegate: Column {
                        required property var modelData
                        spacing: 4

                        Repeater {
                            model: modelData

                            delegate: Rectangle {
                                required property var modelData
                                width: 16
                                height: 16
                                radius: 4
                                color: root.levelColor(modelData.level ?? 0)
                            }
                        }
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 6

                RowLayout {
                    spacing: 8

                    Text {
                        text: `${root.glData?.stats?.total_contributions ?? 0}`
                        color: Colours.palette.m3primary
                        font.family: "Rubik"
                        font.pixelSize: 40
                        font.weight: Font.Bold
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }

                    Text {
                        Layout.alignment: Qt.AlignBaseline
                        text: "contributions / year"
                        color: Colours.palette.m3onSurfaceVariant
                        font.family: "Rubik"
                        font.pixelSize: 14
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }
                }

                RowLayout {
                    spacing: 5

                    MaterialIcon {
                        text: "local_fire_department"
                        color: Colours.palette.m3primary
                        fontStyle: Tokens.font.icon.small
                    }

                    Text {
                        text: `Longest streak: ${root.glData?.stats?.longest_streak ?? 0} days`
                        color: Colours.palette.m3primary
                        font.family: "Rubik"
                        font.pixelSize: 14
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }
                }

                Repeater {
                    model: [
                        { n: `${root.glData?.counts?.projects ?? 0}`,        lbl: "projects" },
                        { n: `${root.glData?.counts?.open_mrs ?? 0}`,        lbl: "open MRs" },
                        { n: `${root.glData?.counts?.reviews ?? 0}`,         lbl: "reviews" },
                        { n: `${root.glData?.counts?.assigned_issues ?? 0}`, lbl: "assigned issues" }
                    ]

                    delegate: RowLayout {
                        required property var modelData
                        spacing: 8

                        Text {
                            text: modelData.n
                            color: Colours.palette.m3onSurface
                            font.family: "Rubik"
                            font.pixelSize: 22
                            font.weight: Font.Bold
                            renderType: Text.NativeRendering
                            Behavior on color { CAnim {} }
                        }

                        Text {
                            text: modelData.lbl
                            color: Colours.palette.m3onSurfaceVariant
                            font.family: "Rubik"
                            font.pixelSize: 14
                            renderType: Text.NativeRendering
                            Behavior on color { CAnim {} }
                        }
                    }
                }
            }
        }

        // Caption + latest 4 activity items
        Text {
            Layout.topMargin: 16
            Layout.bottomMargin: 8
            visible: root.hasData
            text: "Recent activity"
            color: Colours.palette.m3onSurfaceVariant
            font.family: "Rubik"
            font.pixelSize: 13
            renderType: Text.NativeRendering
            Behavior on color { CAnim {} }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 7
            visible: root.hasData

            Repeater {
                model: (root.glData?.activity ?? []).slice(0, 4)

                delegate: RowLayout {
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 12

                    Text {
                        Layout.preferredWidth: 96
                        text: modelData.repo
                        color: Colours.palette.m3primary
                        font.family: "Rubik"
                        font.pixelSize: 13
                        elide: Text.ElideRight
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }

                    Text {
                        Layout.fillWidth: true
                        text: modelData.title
                        color: Colours.palette.m3onSurface
                        font.family: "Rubik"
                        font.pixelSize: 13
                        elide: Text.ElideRight
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }

                    Text {
                        text: root.relativeTime(modelData.date)
                        color: Colours.palette.m3onSurfaceVariant
                        font.family: "Rubik"
                        font.pixelSize: 13
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }
                }
            }
        }

        // Bottom row
        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 12
            visible: root.hasData

            Text {
                text: `${root.glData?.stats?.pushes ?? 0} pushes · ${root.glData?.stats?.mrs ?? 0} MRs · ${root.glData?.stats?.issues ?? 0} issues`
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 13
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }

            Item { Layout.fillWidth: true }

            Text {
                text: root.glData?.fetched_at ? root.relativeTime(root.glData.fetched_at) === "now" ? "synced just now" : `synced ${root.relativeTime(root.glData.fetched_at)} ago` : ""
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 13
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }
        }
    }
}
