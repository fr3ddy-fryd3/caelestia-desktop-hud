pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import Caelestia.Config
import qs.components
import qs.services
import qs.utils

Item {
    id: root

    required property ShellScreen screen
    required property string wallpaperPath
    // True while the wallpaper picker shows a preview: cached cutouts are still
    // used, but no new (expensive) cutout is generated for a previewed image.
    property bool previewing: false

    // Config loaded from ~/.config/caelestia/desktop-hud.json
    property bool configLoaded: false
    property bool clockEnabled: true
    property bool depthEffectEnabled: false
    property string depthMode: "auto"     // "auto", "random", "fixed"
    property string clockStyle: "ios"     // "ios", "cyberpunk", "minimal", "kanji", "neon"
    property string clockSize: "standard" // "mini", "compact", "standard", "large", "huge"
    property string aiModel: "birefnet-general" // "birefnet-general", "bria-rmbg", "isnet-anime", "isnet-general-use", "u2net", "silueta"

    readonly property bool depthActive: root.configLoaded && root.clockEnabled && root.depthEffectEnabled
        && Config.background.wallpaperEnabled && root.wallpaperPath !== ""

    // Cutout state
    readonly property string wallHash: root.wallpaperPath ? Qt.md5(root.wallpaperPath + "_" + root.aiModel) : ""
    readonly property string cutoutDir: `${Paths.cache}/cutouts`
    readonly property string cutoutPath: root.wallHash ? `${root.cutoutDir}/${root.wallHash}.png` : ""
    readonly property string jsonPath: root.wallHash ? `${root.cutoutDir}/${root.wallHash}.json` : ""
    readonly property string rembgPython: `${Quickshell.env("XDG_DATA_HOME") || `${Paths.home}/.local/share`}/caelestia-rembg/bin/python3`

    property bool cutoutExists: false
    property bool analysisExists: false
    property var analysisData: null
    readonly property bool cutoutReady: root.depthActive && cutoutExists && analysisExists && (analysisData?.valid ?? false)

    // Set when a refresh is requested while a check/generation is still running
    // for a previous wallpaper; the chain restarts once that process exits.
    property bool refreshPending: false

    // Layout / positioning
    property real targetX: (root.width - clockContainer.width) / 2
    property real targetY: Math.max(20, root.height * 0.08)
    property real randomSeed: 0

    // Size multiplier based on clockSize
    readonly property real sizeScale: {
        switch (root.clockSize) {
            case "mini":     return 0.13;
            case "compact":  return 0.19;
            case "large":    return 0.36;
            case "huge":     return 0.44;
            case "standard":
            default:         return 0.28;
        }
    }

    readonly property string timeText: `${Time.hourStr}:${Time.minuteStr}${Time.amPmStr ? " " + Time.amPmStr : ""}`

    function applyConfig(dc: var): void {
        root.clockEnabled = dc?.enabled ?? true;
        root.depthEffectEnabled = dc?.depthEffect ?? false;
        root.depthMode = dc?.mode ?? "auto";
        root.clockStyle = dc?.style ?? "ios";
        root.clockSize = dc?.size ?? "standard";
        root.aiModel = dc?.model ?? "birefnet-general";
        root.configLoaded = true;
    }

    // Start (or restart) the cutout pipeline for the current wallpaper/model.
    function refreshCutout(): void {
        root.cutoutExists = false;
        root.analysisExists = false;
        root.analysisData = null;
        root.updatePosition();

        if (!root.depthActive)
            return;
        if (checkCutoutProc.running || rembgProc.running) {
            root.refreshPending = true;
            return;
        }
        root.refreshPending = false;
        checkCutoutProc.running = true;
    }

    // Returns true (and restarts the pipeline) if the inputs changed while a
    // process was running, so its result belongs to an outdated wallpaper.
    function consumePendingRefresh(): bool {
        if (!root.refreshPending)
            return false;
        root.refreshPending = false;
        Qt.callLater(root.refreshCutout);
        return true;
    }

    // Monitor the HUD config file for real-time changes
    FileView {
        id: configFile

        path: `${Paths.config}/desktop-hud.json`
        watchChanges: true
        printErrors: false

        onFileChanged: reload()
        onLoaded: {
            try {
                root.applyConfig(JSON.parse(text())?.depthClock);
            } catch (e) {
                console.warn(`DepthClock: invalid ${path}: ${e}`);
                root.applyConfig(null);
            }
        }
        onLoadFailed: root.applyConfig(null)
    }

    // Monitor the analysis JSON file
    FileView {
        id: jsonFile

        path: root.jsonPath
        watchChanges: true
        printErrors: false

        onFileChanged: reload()
        onLoaded: {
            if (!root.depthActive)
                return;
            try {
                const data = JSON.parse(text());
                root.analysisData = data;
                root.analysisExists = true;
                root.cutoutExists = true;
            } catch (e) {
                root.analysisData = null;
                root.analysisExists = false;
            }
            root.updatePosition();
        }
        onLoadFailed: {
            root.analysisData = null;
            root.analysisExists = false;
            root.updatePosition();
        }
    }

    onWallpaperPathChanged: {
        root.randomSeed = Math.random();
        root.refreshCutout();
    }
    onDepthActiveChanged: root.refreshCutout()
    onAiModelChanged: root.refreshCutout()
    onPreviewingChanged: {
        // A preview just ended: make sure the real wallpaper gets its cutout.
        if (!root.previewing && root.depthActive && !root.cutoutReady)
            root.refreshCutout();
    }

    onDepthModeChanged: root.updatePosition()
    onClockStyleChanged: root.updatePosition()
    onClockSizeChanged: root.updatePosition()

    // Step 1: check whether the cutout PNG and its analysis are already cached
    Process {
        id: checkCutoutProc

        command: ["sh", "-c", "[ -f \"$1\" ] && [ -f \"$2\" ]", "sh", root.cutoutPath, root.jsonPath]
        onExited: code => {
            if (root.consumePendingRefresh())
                return;
            if (code === 0) {
                root.cutoutExists = true;
                root.analysisExists = true;
                jsonFile.reload();
            } else if (!root.previewing) {
                rembgProc.running = true;
            }
        }
    }

    // Step 2: generate the cutout + analysis (serialized with the preload service)
    Process {
        id: rembgProc

        command: [
            root.rembgPython,
            `${Quickshell.shellDir}/scripts/depth_remove.py`,
            "--lock",
            root.aiModel,
            root.wallpaperPath,
            root.cutoutPath,
            root.jsonPath
        ]
        onExited: code => {
            if (root.consumePendingRefresh())
                return;
            if (code === 0) {
                root.cutoutExists = true;
                root.analysisExists = true;
                jsonFile.reload();
            } else {
                root.cutoutExists = false;
                root.updatePosition();
            }
        }
    }

    // Dynamic Position Calculation
    function updatePosition(): void {
        const screenW = root.width > 0 ? root.width : (root.screen?.width ?? 1920);
        const screenH = root.height > 0 ? root.height : (root.screen?.height ?? 1080);
        const clockW = clockContainer.implicitWidth > 0 ? clockContainer.implicitWidth : (screenW * 0.5);
        const clockH = clockContainer.implicitHeight > 0 ? clockContainer.implicitHeight : (screenH * 0.35);

        const defaultX = Math.round((screenW - clockW) / 2);
        const defaultY = Math.round(Math.max(20, screenH * 0.08));

        if (!root.clockEnabled || !root.depthEffectEnabled || root.depthMode === "fixed" || !root.cutoutReady || !root.analysisData?.valid) {
            root.targetX = defaultX;
            root.targetY = defaultY;
            return;
        }

        const data = root.analysisData;
        const imgW = data.image_width || screenW;
        const imgH = data.image_height || screenH;

        // PreserveAspectCrop math
        const rImg = imgW / imgH;
        const rScreen = screenW / screenH;
        let scale = 1.0;
        let dx = 0.0;
        let dy = 0.0;

        if (rImg > rScreen) {
            scale = screenH / imgH;
            dx = (screenW - imgW * scale) / 2.0;
            dy = 0.0;
        } else {
            scale = screenW / imgW;
            dx = 0.0;
            dy = (screenH - imgH * scale) / 2.0;
        }

        function toScreenX(normX: real): real {
            return normX * imgW * scale + dx;
        }
        function toScreenY(normY: real): real {
            return normY * imgH * scale + dy;
        }

        if (root.depthMode === "auto") {
            if (data.smart_center_x !== undefined && data.smart_center_y !== undefined) {
                const margin = 20;
                const calcX = toScreenX(data.smart_center_x) - (clockW / 2.0);
                const calcY = toScreenY(data.smart_center_y) - (clockH / 2.0);
                root.targetX = Math.round(Math.max(margin, Math.min(screenW - clockW - margin, calcX)));
                root.targetY = Math.round(Math.max(margin, Math.min(screenH - clockH - margin, calcY)));
            } else {
                const subjectTopScreenX = toScreenX(data.top_x);
                const subjectTopScreenY = toScreenY(data.top_y);

                // Overlap: bottom 35% of clock overlaps behind top of subject
                const calcY = subjectTopScreenY - (clockH * 0.65);
                const calcX = subjectTopScreenX - (clockW / 2.0);

                if (calcY < 20 || subjectTopScreenY < clockH * 0.5) {
                    root.targetX = defaultX;
                    root.targetY = defaultY;
                } else {
                    const margin = 20;
                    root.targetX = Math.round(Math.max(margin, Math.min(screenW - clockW - margin, calcX)));
                    root.targetY = Math.round(Math.max(margin, Math.min(screenH - clockH - margin, calcY)));
                }
            }
        } else if (root.depthMode === "random") {
            const bbox = data.bbox || [0.2, 0.2, 0.8, 0.8];
            const bboxLeft = toScreenX(bbox[0]);
            const bboxTop = toScreenY(bbox[1]);
            const bboxRight = toScreenX(bbox[2]);
            const bboxBottom = toScreenY(bbox[3]);

            const minClockY = Math.max(20, bboxTop - clockH * 0.7);
            const maxClockY = Math.min(screenH - clockH - 20, bboxBottom - clockH * 0.3);

            const minClockX = Math.max(20, bboxLeft - clockW * 0.7);
            const maxClockX = Math.min(screenW - clockW - 20, bboxRight - clockW * 0.3);

            if (maxClockY >= minClockY && maxClockX >= minClockX) {
                const rand = root.randomSeed;
                const rand2 = ((rand * 9301 + 49297) % 233280) / 233280;
                root.targetX = Math.round(minClockX + rand * (maxClockX - minClockX));
                root.targetY = Math.round(minClockY + rand2 * (maxClockY - minClockY));
            } else {
                root.targetX = defaultX;
                root.targetY = defaultY;
            }
        }
    }

    onWidthChanged: updatePosition()
    onHeightChanged: updatePosition()

    // -------------------------------------------------------------
    // LAYER 2: THE CLOCK (5 MODULAR STYLES)
    // -------------------------------------------------------------
    Item {
        id: clockContainer

        visible: root.clockEnabled
        implicitWidth: layoutLoader.item ? layoutLoader.item.implicitWidth : (root.width * 0.4)
        implicitHeight: layoutLoader.item ? layoutLoader.item.implicitHeight : (root.height * 0.3)
        width: implicitWidth
        height: implicitHeight
        onImplicitWidthChanged: root.updatePosition()
        onImplicitHeightChanged: root.updatePosition()

        x: root.targetX
        y: root.targetY

        Behavior on x { Anim { type: Anim.DefaultSpatial } }
        Behavior on y { Anim { type: Anim.DefaultSpatial } }

        Loader {
            id: layoutLoader
            anchors.centerIn: parent

            sourceComponent: {
                switch (root.clockStyle) {
                    case "cyberpunk": return cyberpunkStyle;
                    case "minimal":   return minimalStyle;
                    case "kanji":     return kanjiStyle;
                    case "neon":      return neonStyle;
                    case "ios":
                    default:          return iosStyle;
                }
            }
        }

        // ==========================================
        // STYLE 1: iOS CLASSIC (default)
        // ==========================================
        Component {
            id: iosStyle

            Column {
                spacing: Math.round(root.height * 0.005)

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: {
                        const str = Time.date.toLocaleDateString(Qt.locale("en_US"), "dddd, MMMM d");
                        return str ? str.charAt(0).toUpperCase() + str.slice(1) : "";
                    }
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 0.16)).weight(Font.Medium).build()
                    color: Colours.palette.m3primary
                    opacity: 0.95
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.timeText
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale)).weight(Font.Black).build()
                    color: Colours.palette.m3primary
                }
            }
        }

        // ==========================================
        // STYLE 2: CYBERPUNK DIGITAL
        // ==========================================
        Component {
            id: cyberpunkStyle

            Column {
                spacing: Math.round(root.height * 0.008)

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: `// SYS.TIME // ${Time.date.toLocaleDateString(Qt.locale("en_US"), "yyyy.MM.dd")} //`
                    font: Tokens.font.mono.size(Math.round(root.height * root.sizeScale * 0.14)).weight(Font.Bold).build()
                    color: Colours.palette.m3tertiary
                    opacity: 0.9
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: `[ ${root.timeText} ]`
                    font: Tokens.font.mono.size(Math.round(root.height * root.sizeScale * 0.92)).weight(Font.Bold).build()
                    color: Colours.palette.m3primary
                }
            }
        }

        // ==========================================
        // STYLE 3: MINIMALIST CLEAN
        // ==========================================
        Component {
            id: minimalStyle

            Column {
                spacing: Math.round(root.height * 0.004)

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: `${Time.hourStr} : ${Time.minuteStr}${Time.amPmStr ? " " + Time.amPmStr : ""}`
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 0.95)).weight(Font.ExtraLight).build()
                    color: Colours.palette.m3onSurface
                    opacity: 0.88
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Time.date.toLocaleDateString(Qt.locale("en_US"), "MMMM d, yyyy").toUpperCase()
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 0.12)).weight(Font.Light).build()
                    color: Colours.palette.m3primary
                    opacity: 0.75
                }
            }
        }

        // ==========================================
        // STYLE 4: KANJI ANIME
        // ==========================================
        Component {
            id: kanjiStyle

            Column {
                spacing: Math.round(root.height * 0.006)

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: `令和 • ${Time.date.toLocaleDateString(Qt.locale("ja_JP"), "M月d日 (ddd)")}`
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 0.15)).weight(Font.Bold).build()
                    color: Colours.palette.m3secondary
                    opacity: 0.95
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.timeText
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale)).weight(Font.ExtraBold).build()
                    color: Colours.palette.m3primary
                }
            }
        }

        // ==========================================
        // STYLE 5: NEON SYNTHWAVE
        // ==========================================
        Component {
            id: neonStyle

            Column {
                spacing: Math.round(root.height * 0.006)

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: `✦ ${Time.date.toLocaleDateString(Qt.locale("en_US"), "dddd").toUpperCase()} ✦`
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 0.14)).weight(Font.Bold).build()
                    color: Colours.palette.m3tertiary
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.timeText
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 1.05)).weight(Font.Black).build()
                    color: Colours.palette.m3primary
                }
            }
        }
    }

    // -------------------------------------------------------------
    // LAYER 3: WALLPAPER CUTOUT (transparent PNG) ABOVE THE CLOCK
    // -------------------------------------------------------------
    Image {
        id: cutoutImage

        visible: root.clockEnabled && root.depthEffectEnabled && root.cutoutReady
        anchors.fill: parent
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        source: root.cutoutReady ? `file://${root.cutoutPath}` : ""
        sourceSize: (width > 100 && height > 100) ? Qt.size(width * ((QsWindow.window as QsWindow)?.devicePixelRatio ?? 1), height * ((QsWindow.window as QsWindow)?.devicePixelRatio ?? 1)) : undefined

        onStatusChanged: {
            if (status === Image.Error && root.cutoutReady) {
                source = "";
                source = `file://${root.cutoutPath}`;
            }
        }
    }
}
