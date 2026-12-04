pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import QtQuick.Layouts
import Caelestia.Config
import Caelestia.Services
import qs.components
import qs.services
import qs.utils

Item {
    id: root

    width: 380
    implicitHeight: col.implicitHeight

    property bool showLyrics: true

    readonly property real headerDividerY: sectionHeader.dividerItem.y
    readonly property var player: Players.active
    readonly property bool hasPlayer: player !== null
    readonly property bool isPlaying: player?.isPlaying ?? false

    // Caelestia's beat tracker only analyses audio while something holds a
    // ServiceRef to it (otherwise bpm stays at its default 120). Hold one while
    // music plays, for the Bongo Cat and the dancing mascots. Created dynamically
    // so a Caelestia without the tracker or ServiceRef just gets no BPM sync
    // (animations at normal speed) instead of a widget that fails to load.
    readonly property real bpm: {
        if (!root.beatRef)  // not analysing: bpm would be the tracker's idle default
            return 0;
        const v = Audio.beatTracker?.bpm ?? 0;
        return v >= 50 && v <= 250 ? v : 0;
    }
    property var beatRef: null

    function updateBeatRef(): void {
        if (root.isPlaying && !root.beatRef && Audio.beatTracker) {
            try {
                const ref = Qt.createQmlObject("import Caelestia.Services; ServiceRef {}", root, "beatRef");
                ref.service = Audio.beatTracker;
                root.beatRef = ref;
            } catch (e) {
                root.beatRef = null;
            }
        } else if (!root.isPlaying && root.beatRef) {
            root.beatRef.destroy();
            root.beatRef = null;
        }
    }

    onIsPlayingChanged: updateBeatRef()
    Component.onCompleted: updateBeatRef()

    readonly property bool hasTrack: {
        if (!hasPlayer) return false;
        const t = (player.trackTitle ?? "").trim();
        return t !== "" && !/^[0.]+$/.test(t);
    }
    readonly property string trackTitle: hasTrack ? player.trackTitle.trim() : "Nothing playing"
    readonly property string trackArtist: {
        if (!hasPlayer) return "Waiting for a player";
        const artist = (player.trackArtist ?? "").trim();
        const album = (player.trackAlbum ?? "").trim();
        if (artist && album) return `${artist} · ${album}`;
        if (artist || album) return artist || album;
        return hasTrack ? "Unknown artist" : "Waiting for a player";
    }
    readonly property string trackKey: hasTrack ? `${trackTitle}|${trackArtist}` : ""
    readonly property string artUrl: Players.getArtUrl(player)
    readonly property bool canSeek: hasPlayer && (player.canSeek ?? false) && (player.positionSupported ?? false) && player.length > 0
    // While the progress bar is pressed/dragged this holds the preview position (0..1), else -1.
    property real seekPreview: -1
    readonly property real progress: {
        if (seekPreview >= 0) return seekPreview;
        if (!hasPlayer || !player.length) return 0.0;
        return Math.max(0.0, Math.min(1.0, (player.position % player.length) / player.length));
    }

    function seekTo(ratio: real): void {
        if (!root.canSeek) return;
        root.player.position = Math.max(0, Math.min(1, ratio)) * root.player.length;
    }

    Timer {
        running: root.isPlaying
        interval: 500
        repeat: true
        triggeredOnStart: true
        onTriggered: Players.active?.positionChanged()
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
            id: sectionHeader
            Layout.fillWidth: true
            title: "NOW PLAYING"
        }

        RowLayout {
            Layout.fillWidth: true
            spacing: 14

            StyledClippingRect {
                Layout.preferredWidth: 64
                Layout.preferredHeight: 64
                radius: 32

                Rectangle {
                    anchors.fill: parent
                    visible: coverImg.status !== Image.Ready
                    gradient: Gradient {
                        orientation: Gradient.Horizontal
                        GradientStop { position: 0.0; color: Colours.palette.m3primary }
                        GradientStop { position: 1.0; color: Colours.palette.m3tertiaryContainer }
                    }
                }

                Image {
                    id: coverImg
                    anchors.fill: parent
                    source: root.artUrl
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    visible: status === Image.Ready
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                Layout.alignment: Qt.AlignVCenter
                spacing: 4

                Text {
                    Layout.fillWidth: true
                    text: root.trackTitle
                    color: Colours.palette.m3onSurface
                    font.family: "Rubik"
                    font.pixelSize: 18
                    font.weight: Font.Bold
                    elide: Text.ElideRight
                    renderType: Text.NativeRendering
                    Behavior on color { CAnim {} }
                }

                Text {
                    Layout.fillWidth: true
                    text: root.trackArtist
                    color: Colours.palette.m3onSurfaceVariant
                    font.family: "Rubik"
                    font.pixelSize: 13
                    elide: Text.ElideRight
                    renderType: Text.NativeRendering
                    Behavior on color { CAnim {} }
                }

                // Progress bar: click or drag to seek
                Rectangle {
                    id: progressTrack
                    Layout.fillWidth: true
                    Layout.topMargin: 2
                    height: seekArea.containsMouse || seekArea.pressed ? 6 : 4
                    radius: height / 2
                    color: Qt.rgba(Colours.palette.m3onSurface.r, Colours.palette.m3onSurface.g, Colours.palette.m3onSurface.b, 0.18)
                    Behavior on height { NumberAnimation { duration: 120 } }

                    Rectangle {
                        width: parent.width * root.progress
                        height: parent.height
                        radius: parent.radius
                        color: Colours.palette.m3primary
                        Behavior on color { CAnim {} }
                        Behavior on width {
                            enabled: root.seekPreview < 0
                            NumberAnimation { duration: 250 }
                        }
                    }

                    MouseArea {
                        id: seekArea
                        // Taller than the 4px bar so it is easy to hit.
                        anchors.fill: parent
                        anchors.topMargin: -8
                        anchors.bottomMargin: -8
                        enabled: root.canSeek
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        preventStealing: true

                        function ratioAt(x: real): real {
                            return Math.max(0, Math.min(1, x / progressTrack.width));
                        }

                        onPressed: mouse => root.seekPreview = ratioAt(mouse.x)
                        onPositionChanged: mouse => {
                            if (pressed) root.seekPreview = ratioAt(mouse.x);
                        }
                        onReleased: mouse => {
                            root.seekTo(ratioAt(mouse.x));
                            root.seekPreview = -1;
                        }
                        onCanceled: root.seekPreview = -1
                    }
                }

                // Previous / play-pause / next controls + lyrics toggle
                Row {
                    Layout.topMargin: 4
                    spacing: 14

                    // Previous
                    MouseArea {
                        width: 24; height: 24
                        cursorShape: Qt.PointingHandCursor
                        enabled: root.player?.canGoPrevious ?? false
                        opacity: enabled ? (containsMouse ? 1.0 : 0.8) : 0.35
                        hoverEnabled: true
                        onClicked: root.player?.previous()
                        MaterialIcon {
                            anchors.centerIn: parent
                            text: "skip_previous"
                            color: Colours.palette.m3onSurface
                            fontStyle: Tokens.font.icon.small
                        }
                    }

                    // Play / Pause
                    MouseArea {
                        width: 26; height: 26
                        cursorShape: Qt.PointingHandCursor
                        enabled: root.player?.canTogglePlaying ?? false
                        opacity: enabled ? (containsMouse ? 1.0 : 0.92) : 0.35
                        hoverEnabled: true
                        onClicked: root.player?.togglePlaying()
                        MaterialIcon {
                            anchors.centerIn: parent
                            text: root.isPlaying ? "pause" : "play_arrow"
                            color: Colours.palette.m3primary
                            fontStyle: Tokens.font.icon.medium
                        }
                    }

                    // Next
                    MouseArea {
                        width: 24; height: 24
                        cursorShape: Qt.PointingHandCursor
                        enabled: root.player?.canGoNext ?? false
                        opacity: enabled ? (containsMouse ? 1.0 : 0.8) : 0.35
                        hoverEnabled: true
                        onClicked: root.player?.next()
                        MaterialIcon {
                            anchors.centerIn: parent
                            text: "skip_next"
                            color: Colours.palette.m3onSurface
                            fontStyle: Tokens.font.icon.small
                        }
                    }

                    // Lyrics on/off
                    MouseArea {
                        width: 24; height: 24
                        cursorShape: Qt.PointingHandCursor
                        hoverEnabled: true
                        opacity: root.showLyrics ? 1.0 : 0.45
                        onClicked: root.showLyrics = !root.showLyrics
                        MaterialIcon {
                            anchors.centerIn: parent
                            text: "lyrics"
                            color: root.showLyrics ? Colours.palette.m3primary : Colours.palette.m3onSurfaceVariant
                            fontStyle: Tokens.font.icon.small
                        }
                    }
                }
            }

            // Bongo Cat: only visible and animated while music is playing
            AnimatedImage {
                id: bongocat
                Layout.preferredWidth: 74
                Layout.preferredHeight: 58
                Layout.alignment: Qt.AlignBottom
                visible: root.isPlaying
                playing: root.isPlaying
                speed: {
                    const adj = Config.general?.mediaGifSpeedAdjustment ?? 0;
                    return root.bpm > 0 && adj > 0 ? root.bpm / adj : 1;
                }
                source: Paths.absolutePath(Config.paths.mediaGif)
                asynchronous: true
                fillMode: AnimatedImage.PreserveAspectFit
            }
        }
    }
}
