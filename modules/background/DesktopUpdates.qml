pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.components
import qs.services
import qs.utils

// Pending updates for the kernel, Caelestia and Quickshell, plus the total count,
// from scripts/updates_hud.py (checkupdates + paru/yay, no root). Checked every
// 30 min; clicking the header checks now.
Item {
    id: root

    width: 430
    implicitHeight: col.implicitHeight
    readonly property bool hasData: root.updData !== null
    // false: widget disabled in desktop-hud.json, no update checks at all
    property bool active: true
    visible: root.hasData

    readonly property string cachePath: `${Paths.cache}/updates.json`
    property var updData: null
    readonly property var items: root.updData?.items ?? []
    readonly property int total: (root.updData?.repo_count ?? 0) + (root.updData?.aur_count ?? 0)
    readonly property bool checking: checkProc.running
    property double now: Date.now()

    function shortVersion(v: string): string {
        return (v ?? "").replace(/-[\d.]+$/, "");  // drop pkgrel
    }

    function statusText(item: var): string {
        if (item.status === "update")
            return item.available ? `${shortVersion(item.installed)} → ${shortVersion(item.available)}` : item.note;
        if (item.status === "rebuild")
            return item.note;
        return "up to date";
    }

    function ago(iso: string): string {
        const ts = Date.parse(iso ?? "");
        if (isNaN(ts)) return "";
        const mins = Math.floor(Math.max(0, root.now - ts) / 60000);
        if (mins < 1) return "checked just now";
        if (mins < 60) return `checked ${mins} min ago`;
        const hrs = Math.floor(mins / 60);
        return hrs < 24 ? `checked ${hrs} h ago` : `checked ${Math.floor(hrs / 24)} d ago`;
    }

    FileView {
        id: cacheFile
        path: root.cachePath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                root.updData = JSON.parse(text());
            } catch (e) {}
        }
    }

    Process {
        id: checkProc
        property bool force: false
        command: ["python3", `${Quickshell.shellDir}/scripts/updates_hud.py`].concat(force ? ["--force"] : [])
        onExited: code => {
            force = false;
            if (code === 0) cacheFile.reload();
        }
    }

    function check(force: bool): void {
        if (checkProc.running) return;
        checkProc.force = force;
        checkProc.running = true;
    }

    Timer {
        interval: 30 * 60 * 1000 // the script skips the check if the cache is fresher than 25 min
        repeat: true
        running: root.active
        triggeredOnStart: true
        onTriggered: root.check(false)
    }

    Timer {
        interval: 60000
        repeat: true
        running: root.active
        onTriggered: root.now = Date.now()
    }

    layer.enabled: true
    layer.effect: MultiEffect {
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, 0.65)
        shadowVerticalOffset: 1
        shadowBlur: 0.45
    }

    // Clicking the header checks for updates now.
    MouseArea {
        anchors.left: parent.left
        anchors.right: parent.right
        height: header.height
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.check(true)
    }

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 0

        DesktopSectionHeader {
            id: header
            Layout.fillWidth: true
            title: root.checking ? "UPDATES · checking…" : root.total > 0 ? `UPDATES · ${root.total}` : "UPDATES"
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 9

            Repeater {
                model: root.items

                delegate: RowLayout {
                    id: itemRow

                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 10

                    Text {
                        Layout.fillWidth: true
                        text: itemRow.modelData.label
                        color: Colours.palette.m3onSurfaceVariant
                        font.family: "Rubik"
                        font.pixelSize: 13
                        elide: Text.ElideRight
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }

                    Text {
                        text: root.statusText(itemRow.modelData)
                        color: itemRow.modelData.status === "update" ? Colours.palette.m3primary
                             : itemRow.modelData.status === "rebuild" ? Colours.palette.m3tertiary
                             : Colours.palette.m3onSurface
                        font.family: "Rubik"
                        font.pixelSize: 13
                        font.weight: itemRow.modelData.status === "ok" ? Font.Normal : Font.Medium
                        renderType: Text.NativeRendering
                        Behavior on color { CAnim {} }
                    }
                }
            }

            Text {
                Layout.fillWidth: true
                visible: root.updData?.kernel?.reboot ?? false
                text: "Reboot to load the updated kernel"
                color: Colours.palette.m3tertiary
                font.family: "Rubik"
                font.pixelSize: 13
                font.weight: Font.Medium
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }
        }

        RowLayout {
            Layout.fillWidth: true
            Layout.topMargin: 14

            Text {
                text: {
                    const parts = [`${root.updData?.repo_count ?? 0} repo`];
                    if (root.updData?.aur_helper)
                        parts.push(`${root.updData?.aur_count ?? 0} AUR`);
                    return parts.join(" · ");
                }
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 12
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }

            Item { Layout.fillWidth: true }

            Text {
                text: (root.updData?.errors?.length ?? 0) > 0 ? root.updData.errors[0] : root.ago(root.updData?.fetched_at)
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 12
                renderType: Text.NativeRendering
                Behavior on color { CAnim {} }
            }
        }
    }
}
