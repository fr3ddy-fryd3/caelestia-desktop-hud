pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
import Caelestia.Config
import Caelestia.Services
import qs.components
import qs.services

Item {
    id: root

    width: 235
    implicitHeight: col.implicitHeight

    // Workaround for the C++ service: lyricsChanged() is emitted BEFORE m_hasLyrics
    // is set to true, so a plain binding on Lyrics.hasLyrics can get stuck at false.
    property bool lyricsReady: Lyrics.hasLyrics || Lyrics.lyrics.length > 0

    function syncLyrics(): void {
        const p = Players.active;
        const key = p ? `${p.trackTitle ?? ""}|${p.trackArtist ?? ""}` : "";
        const trackChanged = !root.hasSyncedTrack || key !== root.lastTrackKey;
        if (trackChanged) {
            root.lastTrackKey = key;
            root.hasSyncedTrack = true;
            root.lastLyricsRequestAt = 0;
            root.lyricsRetries = 0;
        }

        if (!p) {
            if (trackChanged)
                Lyrics.clearTrack();
        } else if (trackChanged || root.retryDue()) {
            if (!trackChanged)
                root.lyricsRetries++;
            root.lastLyricsRequestAt = Date.now();
            Lyrics.setTrack(p.trackArtist, p.trackTitle, p.trackAlbum, p.length);
        }
        root.lyricsReady = Lyrics.hasLyrics || Lyrics.lyrics.length > 0;
    }

    Component.onCompleted: root.syncLyrics()

    Connections {
        target: Lyrics
        function onHasLyricsChanged(): void {
            root.lyricsReady = Lyrics.hasLyrics || Lyrics.lyrics.length > 0;
        }
        function onLyricsChanged(): void {
            root.lyricsReady = Lyrics.hasLyrics || Lyrics.lyrics.length > 0;
        }
    }

    Connections {
        target: Players
        function onActiveChanged(): void { root.syncLyrics(); }
    }

    Connections {
        target: Players.active ?? null
        function onTrackTitleChanged(): void { root.syncLyrics(); }
        function onTrackArtistChanged(): void { root.syncLyrics(); }
    }

    // Tracks without lyrics (instrumentals, obscure releases) are retried a few
    // times, not every 30 s forever.
    readonly property int maxLyricsRetries: 3
    property int lyricsRetries: 0

    function retryDue(): bool {
        return Players.active !== null
            && !Lyrics.hasLyrics
            && !Lyrics.loading
            && root.lyricsRetries < root.maxLyricsRetries
            && Date.now() - root.lastLyricsRequestAt >= 30000;
    }

    property int activeIdx: 0
    property string lastTrackKey: ""
    property double lastLyricsRequestAt: 0
    property bool hasSyncedTrack: false

    Timer {
        interval: 350
        repeat: true
        running: true
        triggeredOnStart: true
        onTriggered: {
            const p = Players.active;
            const key = p ? `${p.trackTitle ?? ""}|${p.trackArtist ?? ""}` : "";
            if (key !== root.lastTrackKey || root.retryDue())
                root.syncLyrics();
            root.lyricsReady = Lyrics.hasLyrics || Lyrics.lyrics.length > 0;
            root.activeIdx = Lyrics.indexForTime(p?.position ?? 0);
        }
    }

    readonly property var    lines: Lyrics.lyrics
    readonly property string prev2:  activeIdx >= 2                ? (lines[activeIdx - 2] ?? "") : ""
    readonly property string prev1:  activeIdx >= 1                ? (lines[activeIdx - 1] ?? "") : ""
    readonly property string cur:    lines.length > 0 && activeIdx >= 0 ? (lines[activeIdx] ?? "·  ·  ·") : "·  ·  ·"
    readonly property string next1: (activeIdx + 1) < lines.length ? (lines[activeIdx + 1] ?? "") : ""
    readonly property string next2: (activeIdx + 2) < lines.length ? (lines[activeIdx + 2] ?? "") : ""

    layer.enabled: true
    layer.effect: MultiEffect {
        shadowEnabled: true
        shadowColor: Qt.rgba(0, 0, 0, 0.65)
        shadowVerticalOffset: 1
        shadowBlur: 0.45
    }

    Column {
        id: col
        width: parent.width
        spacing: 7

        Text {
            width: parent.width; text: root.prev2; visible: text !== ""
            opacity: 0.25; color: Colours.palette.m3onSurface
            font { family: "Rubik"; pixelSize: 13 }
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere; renderType: Text.NativeRendering
        }
        Text {
            width: parent.width; text: root.prev1; visible: text !== ""
            opacity: 0.50; color: Colours.palette.m3onSurface
            font { family: "Rubik"; pixelSize: 15 }
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere; renderType: Text.NativeRendering
        }

        Text {
            id: activeLine
            width: parent.width
            text: root.cur
            color: Colours.palette.m3primary
            font { family: "Rubik"; pixelSize: 19; weight: Font.Bold }
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere
            renderType: Text.NativeRendering
            Behavior on text {
                SequentialAnimation {
                    NumberAnimation { target: activeLine; property: "opacity"; to: 0; duration: 90 }
                    PropertyAction {}
                    NumberAnimation { target: activeLine; property: "opacity"; to: 1; duration: 200 }
                }
            }
            Behavior on color { CAnim {} }
        }

        Text {
            width: parent.width; text: root.next1; visible: text !== ""
            opacity: 0.50; color: Colours.palette.m3onSurface
            font { family: "Rubik"; pixelSize: 15 }
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere; renderType: Text.NativeRendering
        }
        Text {
            width: parent.width; text: root.next2; visible: text !== ""
            opacity: 0.25; color: Colours.palette.m3onSurface
            font { family: "Rubik"; pixelSize: 13 }
            wrapMode: Text.WrapAtWordBoundaryOrAnywhere; renderType: Text.NativeRendering
        }
    }
}
