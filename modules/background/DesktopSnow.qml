pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Particles
import Quickshell
import Quickshell.Io
import qs.utils

// Falling snow in two depth layers: small slow "far" flakes and bigger faster
// "near" ones. Background.qml uses two instances, the far layer behind the
// depth-clock subject and the near layer in front of it.
// The on/off state lives in $XDG_STATE_HOME/caelestia/desktop-hud-state.json, so it
// survives restarts and every monitor and layer follows the same toggle.
Item {
    id: root

    // "far", "near" or "both"
    property string layerName: "both"
    readonly property bool hasFar: root.layerName !== "near"
    readonly property bool hasNear: root.layerName !== "far"

    property bool snowing: false
    // Emitters run while snowing; the particle system keeps running a bit longer so
    // the flakes already in the air fall out, then stops completely (no GPU work).
    readonly property bool active: root.snowing && root.visible && root.width > 0
    property bool systemRunning: false
    readonly property int fallTime: Math.round(root.height / 45 * 1000) + 2000

    onActiveChanged: {
        if (root.active) {
            stopTimer.stop();
            root.systemRunning = true;
        } else {
            stopTimer.restart();
        }
    }

    Timer {
        id: stopTimer
        interval: root.fallTime
        onTriggered: root.systemRunning = false
    }

    readonly property string statePath: `${Paths.state}/desktop-hud-state.json`
    property var stateData: ({})

    function toggle(): void {
        const next = Object.assign({}, root.stateData, { snow: !root.snowing });
        root.stateData = next;
        root.snowing = next.snow;
        stateFile.setText(JSON.stringify(next, null, 2) + "\n");
    }

    FileView {
        id: stateFile

        path: root.statePath
        watchChanges: true
        printErrors: false
        atomicWrites: true

        onFileChanged: reload()
        onLoaded: {
            try {
                const data = JSON.parse(text());
                root.stateData = (data && typeof data === "object") ? data : {};
            } catch (e) {
                root.stateData = {};
            }
            root.snowing = root.stateData.snow === true;
        }
    }

    // Density scales with the screen area (reference 1920x1080).
    readonly property real density: (width * height) / (1920 * 1080)

    ParticleSystem {
        id: particles

        anchors.fill: parent
        running: root.systemRunning
    }

    // Far layer: small, slow, dim flakes
    Emitter {
        system: particles
        group: "far"
        enabled: root.active && root.hasFar
        x: -50
        y: -20
        width: root.width + 100
        height: 1
        emitRate: Math.max(4, 22 * root.density)
        lifeSpan: root.fallTime
        size: 5
        sizeVariation: 2
        velocity: AngleDirection {
            angle: 90
            angleVariation: 12
            magnitude: 45
            magnitudeVariation: 15
        }
    }

    // Near layer: bigger, faster flakes
    Emitter {
        system: particles
        group: "near"
        enabled: root.active && root.hasNear
        x: -50
        y: -30
        width: root.width + 100
        height: 1
        emitRate: Math.max(2, 9 * root.density)
        lifeSpan: Math.round(root.height / 85 * 1000) + 2000
        size: 10
        sizeVariation: 4
        velocity: AngleDirection {
            angle: 90
            angleVariation: 15
            magnitude: 85
            magnitudeVariation: 30
        }
    }

    // Gentle sideways sway
    Wander {
        system: particles
        groups: ["far", "near"]
        xVariance: 40
        pace: 60
        affectedParameter: Wander.Velocity
    }

    ImageParticle {
        system: particles
        groups: ["far"]
        source: Qt.resolvedUrl("../../assets/snowflake.png")
        color: Qt.rgba(1, 1, 1, 0.55)
        alphaVariation: 0.25
    }

    ImageParticle {
        system: particles
        groups: ["near"]
        source: Qt.resolvedUrl("../../assets/snowflake.png")
        color: Qt.rgba(1, 1, 1, 0.85)
        alphaVariation: 0.2
    }
}
