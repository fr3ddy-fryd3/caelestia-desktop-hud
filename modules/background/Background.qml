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

        // Parallax: every layer moves by (its depth) x (ox, oy). Wallpaper 0.3,
        // far snow 0.5, clock 0.6, cut-out subject 1.0, near snow 1.4; the widgets
        // stay put. Driven by the cursor and by a short sway when this monitor
        // switches workspace. "parallax" in ~/.config/caelestia/desktop-hud.json.
        Item {
            id: parallax

            visible: false

            property bool enabled: false
            property bool followCursor: true
            property bool workspaces: true
            property real strength: 1

            property real cursorX: 0  // -1 .. 1
            property real cursorY: 0
            property real kick: 0     // workspace sway, -1 .. 1

            // Which layers take part ("layers" in the config); a layer that doesn't
            // stays put like the widgets.
            property bool moveWallpaper: true
            property bool moveSubject: true
            property bool moveClock: false
            property bool moveSnow: true

            readonly property real bgDepth: moveWallpaper ? 0.3 : 0
            readonly property real farSnowDepth: moveSnow ? 0.5 : 0
            readonly property real nearSnowDepth: moveSnow ? 1.4 : 0
            readonly property real amp: 24 * hud.vs * Math.max(0, Math.min(3, strength))
            readonly property real maxOffset: amp * 1.3
            readonly property real targetX: enabled ? Math.max(-maxOffset, Math.min(maxOffset, (-cursorX + kick) * amp)) : 0
            readonly property real targetY: enabled ? Math.max(-maxOffset, Math.min(maxOffset, -cursorY * amp * 0.6)) : 0

            // Smoothed offset of a depth-1.0 layer: eased towards the target once per
            // rendered frame (frame-rate independent), idle once it gets there.
            property real ox: 0
            property real oy: 0

            onTargetXChanged: easing.start()
            onTargetYChanged: easing.start()

            FrameAnimation {
                id: easing

                onTriggered: {
                    const k = 1 - Math.exp(-Math.min(frameTime, 0.1) * 7);
                    const dx = parallax.targetX - parallax.ox;
                    const dy = parallax.targetY - parallax.oy;
                    if (Math.abs(dx) < 0.05 && Math.abs(dy) < 0.05) {
                        parallax.ox = parallax.targetX;
                        parallax.oy = parallax.targetY;
                        stop();
                        return;
                    }
                    parallax.ox += dx * k;
                    parallax.oy += dy * k;
                }
            }

            // The desktop of this monitor is visible: no windows on its workspace and
            // no special workspace open (same test as Caelestia's edge gestures).
            readonly property var monitor: Hypr.monitorFor(win.modelData)
            readonly property bool desktopVisible: !(monitor?.lastIpcObject?.specialWorkspace?.name)
                && !((monitor?.activeWorkspace?.lastIpcObject?.windows ?? 0) > 0)

            // Cursor position straight from Hyprland (its request socket, no process
            // per query): the background itself doesn't see the cursor over the bar,
            // panels or the edge-gesture band. Polled only while the desktop is visible.
            readonly property string hyprSocket: {
                const sig = Quickshell.env("HYPRLAND_INSTANCE_SIGNATURE");
                const dir = Quickshell.env("XDG_RUNTIME_DIR");
                return sig && dir ? `${dir}/hypr/${sig}/.socket.sock` : "";
            }

            Socket {
                id: cursorSocket

                path: parallax.hyprSocket
                onConnectionStateChanged: {
                    if (connected) {
                        write("j/cursorpos");
                        flush();
                    }
                }
                parser: SplitParser {
                    splitMarker: "}"
                    onRead: data => {
                        // Close from our side before Hyprland does, so Quickshell
                        // doesn't log a "peer closed" warning for every query.
                        cursorSocket.connected = false;
                        try {
                            const pos = JSON.parse(data + "}");
                            parallax.setCursor(pos.x, pos.y);
                        } catch (e) {}
                    }
                }
            }

            // 30 Hz while the cursor moves (the easing is slower than that anyway),
            // ~8 Hz once it has been still for a moment.
            property int stillReads: 0

            Timer {
                interval: parallax.stillReads > 15 ? 120 : 33
                repeat: true
                running: parallax.enabled && parallax.followCursor && parallax.desktopVisible && parallax.hyprSocket !== ""
                onTriggered: {
                    if (!cursorSocket.connected)
                        cursorSocket.connected = true;  // Hyprland answers and closes
                }
            }

            // Global (layout) coordinates -> -1 .. 1 on this monitor; a cursor on
            // another monitor leaves the scene where it is.
            function setCursor(gx: real, gy: real): void {
                const sc = win.modelData;
                if (sc.width <= 0 || sc.height <= 0)
                    return;
                const lx = gx - sc.x;
                const ly = gy - sc.y;
                if (lx < 0 || ly < 0 || lx > sc.width || ly > sc.height) {
                    stillReads++;
                    return;
                }
                const nx = lx / sc.width * 2 - 1;
                const ny = ly / sc.height * 2 - 1;
                stillReads = (nx === cursorX && ny === cursorY) ? stillReads + 1 : 0;
                cursorX = nx;
                cursorY = ny;
            }

            // The wallpaper (and the subject, to stay aligned with it) is enlarged
            // just enough that its edges never come into view.
            readonly property real scale: enabled && bgDepth > 0
                ? 1 + 2 * (bgDepth * maxOffset * 1.15 + 2) / Math.max(1, Math.min(win.width, win.height))
                : 1

            onFollowCursorChanged: if (!followCursor) { cursorX = 0; cursorY = 0; }

            readonly property int wsId: Hypr.monitorFor(win.modelData)?.activeWorkspace?.id ?? 0
            property int lastWsId: 0
            onWsIdChanged: {
                if (enabled && workspaces && lastWsId > 0 && wsId > 0 && wsId !== lastWsId) {
                    // Moving to a workspace on the right slides the scene left, then back.
                    kickAnim.dir = wsId > lastWsId ? -1 : 1;
                    kickAnim.restart();
                }
                lastWsId = wsId;
            }

            SequentialAnimation {
                id: kickAnim

                property real dir: 0

                NumberAnimation { target: parallax; property: "kick"; to: kickAnim.dir; duration: 220; easing.type: Easing.OutCubic }
                NumberAnimation { target: parallax; property: "kick"; to: 0; duration: 1100; easing.type: Easing.InOutCubic }
            }
        }

        Item {
            id: behindClock

            anchors.fill: parent

            Item {
                id: bgLayer

                anchors.fill: parent
                transform: [
                    Scale {
                        origin.x: bgLayer.width / 2
                        origin.y: bgLayer.height / 2
                        xScale: parallax.scale
                        yScale: parallax.scale
                    },
                    Translate {
                        x: parallax.ox * parallax.bgDepth
                        y: parallax.oy * parallax.bgDepth
                    }
                ]

                Loader {
                    id: wallpaper

                    asynchronous: true

                    anchors.fill: parent
                    active: Config.background.wallpaperEnabled

                    sourceComponent: Wallpaper {}
                }

                // The wallpaper with the subject painted over (only that area is
                // opaque), so the subject can move on its own without a ghost.
                Image {
                    id: plateImage

                    anchors.fill: parent
                    visible: depthClock.plateVisible && status === Image.Ready
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    cache: false
                    source: depthClock.plateVisible ? `file://${depthClock.platePath}` : ""
                    sourceSize: (width > 100 && height > 100) ? Qt.size(width * ((QsWindow.window as QsWindow)?.devicePixelRatio ?? 1), height * ((QsWindow.window as QsWindow)?.devicePixelRatio ?? 1)) : undefined
                }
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

        // Far snow: behind the clock and the cut-out subject
        DesktopSnow {
            id: farSnow

            anchors.fill: parent
            layerName: "far"
            transform: Translate {
                x: parallax.ox * parallax.farSnowDepth
                y: parallax.oy * parallax.farSnowDepth
            }
        }

        DepthClock {
            id: depthClock

            anchors.fill: parent
            screen: win.screen
            wallpaperPath: Wallpapers.current
            previewing: Wallpapers.showPreview

            // The plate is only needed when the subject moves apart from the wallpaper.
            parallaxEnabled: parallax.enabled && parallax.moveSubject
            parallaxX: parallax.ox
            parallaxY: parallax.oy
            parallaxScale: parallax.scale
            clockMoves: parallax.moveClock
            // The clock keeps clear of the frame and of every visible widget.
            avoidLeft: hud.leftX
            avoidRight: hud.rightMargin
            avoidTop: hud.topY
            avoidBottom: hud.bottomMargin
            // Each widget column counts as one block (top to bottom of its widgets),
            // so the clock never sits between widgets and doesn't move when a list grows.
            avoidRects: {
                const pad = Math.round(hud.gap / 2);
                const block = items => {
                    const vis = items.filter(i => i && i.visible && i.width > 0 && i.height > 0);
                    if (vis.length === 0)
                        return null;
                    const x0 = Math.min(...vis.map(i => i.x)), y0 = Math.min(...vis.map(i => i.y));
                    const x1 = Math.max(...vis.map(i => i.x + i.width)), y1 = Math.max(...vis.map(i => i.y + i.height));
                    return { x: x0 - pad, y: y0 - pad, w: x1 - x0 + 2 * pad, h: y1 - y0 + 2 * pad };
                };
                return [
                    block([weather, todo, desktopLyrics, nowPlaying, danceMascot]),
                    block([updates, system, gitlab]),
                    block([snowButton])
                ].filter(r => r !== null);
            }
            // Until the plate is shown the subject is still in the wallpaper, so the
            // cut-out moves with it; then it eases to its own depth.
            subjectDepth: plateImage.visible ? 1 : parallax.bgDepth
        }

        // Near snow: in front of the subject, below the widgets
        DesktopSnow {
            id: snow

            anchors.fill: parent
            layerName: "near"
            transform: Translate {
                x: parallax.ox * parallax.nearSnowDepth
                y: parallax.oy * parallax.nearSnowDepth
            }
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

        function applyHudConfig(cfg: var): void {
            const w = cfg?.widgets;
            hud.showSystem = w?.system !== false;
            hud.showUpdates = w?.updates !== false;
            hud.widgetsLoaded = true;

            const p = cfg?.parallax;
            parallax.enabled = p?.enabled !== false;
            parallax.followCursor = p?.cursor !== false;
            parallax.workspaces = p?.workspaces !== false;
            parallax.strength = typeof p?.strength === "number" ? p.strength : 1;
            const l = p?.layers;
            parallax.moveWallpaper = l?.wallpaper !== false;
            parallax.moveSubject = l?.subject !== false;
            parallax.moveClock = l?.clock === true;
            parallax.moveSnow = l?.snow !== false;
        }

        FileView {
            path: `${Paths.config}/desktop-hud.json`
            watchChanges: true
            printErrors: false

            onFileChanged: reload()
            onLoaded: {
                try {
                    hud.applyHudConfig(JSON.parse(text()));
                } catch (e) {
                    hud.applyHudConfig(null);
                }
            }
            onLoadFailed: hud.applyHudConfig(null)
        }
        }

        // Left column: weather and to-do stacked from the top, player pinned to the bottom
        DesktopWeather {
            id: weather
            x: hud.leftX
            y: hud.topY
        }

        DesktopTodo {
            id: todo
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
            id: updates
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
