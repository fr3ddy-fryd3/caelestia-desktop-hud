pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Caelestia.Config
import qs.components
import qs.components.containers
import qs.components.controls
import qs.services
import qs.utils

Variants {
    model: Screens.screens.filter(s => GlobalConfig.forScreen(s.name).background.enabled)

    StyledWindow {
        id: win

        required property ShellScreen modelData

        screen: modelData
        name: "background"
        WlrLayershell.exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: contentItem.Config.background.wallpaperEnabled ? WlrLayer.Background : WlrLayer.Bottom
        color: contentItem.Config.background.wallpaperEnabled ? "black" : "transparent"
        surfaceFormat.opaque: false

        anchors.top: true
        anchors.bottom: true
        anchors.left: true
        anchors.right: true

        ShellState.ComponentRef {
            screen: win.screen
            slot: "background"
            component: win
        }

        Item {
            id: behindClock

            anchors.fill: parent

            Loader {
                id: wallpaper

                asynchronous: true

                anchors.fill: parent
                active: Config.background.wallpaperEnabled

                sourceComponent: Wallpaper {}
            }

            Visualiser {
                anchors.fill: parent
                screen: win.modelData
                wallpaper: wallpaper
            }

            // Left contrast gradient (520px)
            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.left: parent.left
                width: 520
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: Qt.rgba(10 / 255, 6 / 255, 8 / 255, 0.50) }
                    GradientStop { position: 1.0; color: "transparent" }
                }
            }

            // Right contrast gradient (640px)
            Rectangle {
                anchors.top: parent.top
                anchors.bottom: parent.bottom
                anchors.right: parent.right
                width: 640
                gradient: Gradient {
                    orientation: Gradient.Horizontal
                    GradientStop { position: 0.0; color: "transparent" }
                    GradientStop { position: 1.0; color: Qt.rgba(10 / 255, 6 / 255, 8 / 255, 0.62) }
                }
            }
        }

        DepthClock {
            id: depthClock

            anchors.fill: parent
            screen: win.screen
            wallpaperPath: Wallpapers.current
            previewing: Wallpapers.showPreview
        }

        // Falling snow: above the wallpaper and the depth cutout, below the widgets
        DesktopSnow {
            id: snow

            anchors.fill: parent
        }

        // Layout metrics. Widgets keep the same visible distance (`margin`) from
        // Caelestia's frame on every side: on the left that is the bar (its real,
        // current width, taken from the bar itself), elsewhere the border.
        // Spacing between stacked widgets scales with the screen height
        // (reference 1080), so the layout fits 16:9 and 16:10 alike.
        Item {
            id: hud

            anchors.fill: parent

            // On an empty workspace Caelestia's drawers window takes all input in
            // a band along the frame (as wide as the largest panel dragThreshold)
            // for its drag-to-open gestures. Widgets inside that band are drawn but
            // never get clicks, so the margin always clears it.
            readonly property int preferredMargin: 50
            readonly property int dragBand: {
                let band = 0;
                for (const panel of ["dashboard", "launcher", "session", "sidebar"])
                    if (Config[panel].enabled)
                        band = Math.max(band, Config[panel].dragThreshold);
                return band;
            }
            readonly property int margin: Math.max(preferredMargin, dragBand + 6)
            readonly property var bar: ShellState.componentsFor(win.modelData)?.bar ?? null
            readonly property int barWidth: bar ? bar.implicitWidth : Tokens.sizes.bar.innerWidth + 2 * Tokens.padding.small
            readonly property int border: Config.border.thickness

            readonly property int leftX: barWidth + margin
            readonly property int rightMargin: border + margin
            readonly property int topY: border + margin
            readonly property int bottomMargin: border + margin

            readonly property real vs: height > 0 ? height / 1080 : 1
            readonly property int gap: Math.round(48 * vs)

        // Optional widgets, "widgets" in ~/.config/caelestia/desktop-hud.json
        // (missing keys = enabled). Nothing is shown until the file is read, so a
        // disabled widget never flashes in at startup.
        property bool widgetsLoaded: false
        property bool showSystem: true
        property bool showUpdates: true

        function applyWidgets(w: var): void {
            hud.showSystem = w?.system !== false;
            hud.showUpdates = w?.updates !== false;
            hud.widgetsLoaded = true;
        }

        FileView {
            path: `${Paths.config}/desktop-hud.json`
            watchChanges: true
            printErrors: false

            onFileChanged: reload()
            onLoaded: {
                try {
                    hud.applyWidgets(JSON.parse(text())?.widgets);
                } catch (e) {
                    hud.applyWidgets(null);
                }
            }
            onLoadFailed: hud.applyWidgets(null)
        }
        }

        // Left column: weather and to-do stacked from the top, player pinned to the bottom
        DesktopWeather {
            id: weather
            x: hud.leftX
            y: hud.topY
        }

        DesktopTodo {
            x: hud.leftX
            anchors.top: weather.bottom
            anchors.topMargin: hud.gap
        }

        DesktopLyrics {
            id: desktopLyrics
            x: hud.leftX
            anchors.bottom: nowPlaying.top
            anchors.bottomMargin: 12
            visible: desktopLyrics.lyricsReady && nowPlaying.showLyrics
        }

        AnimatedImage {
            id: danceMascot
            // bpm: the tempo the animation is drawn at (both dance at ~157 BPM,
            // measured from their motion), so it can follow the music's tempo.
            readonly property var mascots: [
                { source: Qt.resolvedUrl("../../assets/shigurepls.webp"), bpm: 157 },
                { source: Qt.resolvedUrl("../../assets/konatapls.gif"), bpm: 157 }
            ]
            property int mascotIdx: Math.floor(Math.random() * mascots.length)

            function pickNext(): void {
                if (mascots.length <= 1)
                    return;
                mascotIdx = (mascotIdx + 1 + Math.floor(Math.random() * (mascots.length - 1))) % mascots.length;
            }

            width: 140
            height: 108
            anchors.right: nowPlaying.right
            y: nowPlaying.y + nowPlaying.headerDividerY - height
            visible: nowPlaying.hasTrack
            playing: visible && nowPlaying.isPlaying
            asynchronous: true
            source: mascots[mascotIdx].source

            // Playback speed = track BPM / animation BPM, folded by octaves into
            // ~0.7-1.4x: a slow song gets double-time steps instead of slow motion,
            // a fast one half-time instead of a frantic loop.
            speed: {
                const bpm = nowPlaying.bpm;  // 0 when Caelestia has no beat tracker
                if (bpm <= 0)
                    return 1;
                let ratio = bpm / mascots[mascotIdx].bpm;
                while (ratio < Math.SQRT1_2)
                    ratio *= 2;
                while (ratio >= Math.SQRT2)
                    ratio /= 2;
                return ratio;
            }
            Behavior on speed {
                NumberAnimation { duration: 1200; easing.type: Easing.InOutQuad }
            }
            fillMode: AnimatedImage.PreserveAspectFit
            horizontalAlignment: Image.AlignRight
            verticalAlignment: Image.AlignBottom
            z: 2

            Connections {
                target: nowPlaying
                function onTrackKeyChanged(): void {
                    danceMascot.pickNext();
                }
                function onShowLyricsChanged(): void {
                    danceMascot.pickNext();
                }
            }
        }

        DesktopNowPlaying {
            id: nowPlaying
            x: hud.leftX
            anchors.bottom: parent.bottom
            anchors.bottomMargin: hud.bottomMargin
        }

        // Right column, pinned to the bottom like Now Playing: GitLab activity at
        // the bottom, system monitor above it
        // Hidden on screens too short for it to fit under the snow button
        DesktopUpdates {
            active: hud.widgetsLoaded && hud.showUpdates
            visible: active && hasData && y >= snowButton.y + snowButton.height + 16
            anchors.right: parent.right
            anchors.rightMargin: hud.rightMargin
            anchors.bottom: system.visible ? system.top : gitlab.top
            anchors.bottomMargin: Math.round(56 * hud.vs)
        }

        DesktopSystem {
            id: system

            active: hud.widgetsLoaded && hud.showSystem
            visible: active
            anchors.right: parent.right
            anchors.rightMargin: hud.rightMargin
            anchors.bottom: gitlab.top
            anchors.bottomMargin: Math.round(56 * hud.vs)
        }

        Loader {
            id: clockLoader

            asynchronous: true
            active: Config.background.desktopClock.enabled

            anchors.margins: Tokens.padding.extraLargeIncreased
            anchors.leftMargin: Tokens.padding.extraLargeIncreased + Tokens.sizes.bar.innerWidth + Math.max(Tokens.padding.small, Config.border.thickness)

            state: Config.background.desktopClock.position
            states: [
                State {
                    name: "top-left"

                    AnchorChanges {
                        target: clockLoader
                        anchors.top: parent.top
                        anchors.left: parent.left
                    }
                },
                State {
                    name: "top-center"

                    AnchorChanges {
                        target: clockLoader
                        anchors.top: parent.top
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                },
                State {
                    name: "top-right"

                    AnchorChanges {
                        target: clockLoader
                        anchors.top: parent.top
                        anchors.right: parent.right
                    }
                },
                State {
                    name: "middle-left"

                    AnchorChanges {
                        target: clockLoader
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.left: parent.left
                    }
                },
                State {
                    name: "middle-center"

                    AnchorChanges {
                        target: clockLoader
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                },
                State {
                    name: "middle-right"

                    AnchorChanges {
                        target: clockLoader
                        anchors.verticalCenter: parent.verticalCenter
                        anchors.right: parent.right
                    }
                },
                State {
                    name: "bottom-left"

                    AnchorChanges {
                        target: clockLoader
                        anchors.bottom: parent.bottom
                        anchors.left: parent.left
                    }
                },
                State {
                    name: "bottom-center"

                    AnchorChanges {
                        target: clockLoader
                        anchors.bottom: parent.bottom
                        anchors.horizontalCenter: parent.horizontalCenter
                    }
                },
                State {
                    name: "bottom-right"

                    AnchorChanges {
                        target: clockLoader
                        anchors.bottom: parent.bottom
                        anchors.right: parent.right
                    }
                }
            ]

            transitions: Transition {
                AnchorAnim {}
            }

            sourceComponent: DesktopClock {
                wallpaper: behindClock
                absX: clockLoader.x
                absY: clockLoader.y
            }
        }

        // Snow on/off, top-right corner. Caelestia's own IconButton, so the icon is
        // centred the way Material Symbols need and it matches the shell's toggles.
        IconButton {
            id: snowButton

            anchors.right: parent.right
            anchors.rightMargin: hud.rightMargin
            y: hud.topY

            type: IconButton.Tonal
            isRound: true
            // The state lives in DesktopSnow (shared by all monitors), not in the button.
            isToggle: false
            internalChecked: snow.snowing
            inactiveColour: Qt.alpha(Colours.palette.m3secondaryContainer, hovered ? 0.85 : 0.55)
            icon: "ac_unit"
            label.fill: snow.snowing ? 1 : 0

            onClicked: snow.toggle()
        }

        GitlabActivity {
            id: gitlab
            anchors.right: parent.right
            anchors.rightMargin: hud.rightMargin
            anchors.bottom: parent.bottom
            anchors.bottomMargin: hud.bottomMargin
        }
    }
}
