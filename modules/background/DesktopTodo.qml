pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.components
import qs.services
import qs.utils

// GitLab To-Do list (mentions, review requests, assignments, ...), fetched by
// scripts/gitlab_hud.py through glab. Clicking an item opens it in the browser.
Item {
    id: root

    width: 380
    implicitHeight: col.implicitHeight

    readonly property int maxItems: 6
    readonly property string cachePath: `${Paths.cache}/gitlab_todos.json`
    property var todoData: null
    readonly property var todos: root.todoData?.todos ?? []

    FileView {
        id: cacheFile
        path: root.cachePath
        watchChanges: true
        printErrors: false
        onFileChanged: reload()
        onLoaded: {
            try {
                root.todoData = JSON.parse(text());
            } catch (e) {}
        }
    }

    Process {
        id: fetchProc
        command: ["python3", `${Quickshell.shellDir}/scripts/gitlab_hud.py`, "todos"]
        onExited: code => {
            if (code === 0) cacheFile.reload();
        }
    }

    Timer {
        interval: 120000 // 2 min (the script skips the fetch if the cache is fresher)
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

    ColumnLayout {
        id: col
        width: parent.width
        spacing: 0

        DesktopSectionHeader {
            Layout.fillWidth: true
            title: root.todos.length > 0 ? `TO DO · ${root.todos.length}` : "TO DO"
        }

        Text {
            Layout.fillWidth: true
            visible: root.todos.length === 0
            text: root.todoData ? "All caught up" : "Waiting for GitLab..."
            color: Colours.palette.m3onSurfaceVariant
            font.family: "Rubik"
            font.pixelSize: 16
            renderType: Text.NativeRendering
            Behavior on color { CAnim {} }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 10

            Repeater {
                model: root.todos.slice(0, root.maxItems)

                delegate: Item {
                    id: todoRow

                    required property var modelData
                    Layout.fillWidth: true
                    implicitHeight: rowLayout.implicitHeight

                    MouseArea {
                        id: todoMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        enabled: (todoRow.modelData.url ?? "") !== ""
                        cursorShape: Qt.PointingHandCursor
                        onClicked: Qt.openUrlExternally(todoRow.modelData.url)
                    }

                    RowLayout {
                        id: rowLayout
                        width: parent.width
                        spacing: 12

                        Rectangle {
                            Layout.alignment: Qt.AlignTop
                            Layout.topMargin: 3
                            width: 16
                            height: 16
                            radius: 8
                            color: "transparent"
                            border.width: 1.5
                            border.color: Qt.rgba(Colours.palette.m3onSurface.r, Colours.palette.m3onSurface.g, Colours.palette.m3onSurface.b, 0.75)
                        }

                        ColumnLayout {
                            Layout.fillWidth: true
                            spacing: 1

                            Text {
                                Layout.fillWidth: true
                                text: todoRow.modelData.title
                                color: todoMouse.containsMouse ? Colours.palette.m3primary : Colours.palette.m3onSurface
                                font.family: "Rubik"
                                font.pixelSize: 16
                                elide: Text.ElideRight
                                renderType: Text.NativeRendering
                                Behavior on color { CAnim {} }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: [todoRow.modelData.action, `${todoRow.modelData.project}${todoRow.modelData.ref}`].filter(s => s).join(" · ")
                                color: Colours.palette.m3onSurfaceVariant
                                font.family: "Rubik"
                                font.pixelSize: 12
                                elide: Text.ElideRight
                                renderType: Text.NativeRendering
                                Behavior on color { CAnim {} }
                            }
                        }
                    }
                }
            }

            Text {
                visible: root.todos.length > root.maxItems
                text: `+${root.todos.length - root.maxItems} more`
                color: Colours.palette.m3onSurfaceVariant
                font.family: "Rubik"
                font.pixelSize: 12
                renderType: Text.NativeRendering
            }
        }
    }
}
