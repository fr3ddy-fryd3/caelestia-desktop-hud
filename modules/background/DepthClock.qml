pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Effects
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

    // Parallax, driven by Background.qml: (parallaxX, parallaxY) is the offset of
    // the nearest layer (the cut-out subject); the clock moves `clockDepth` of it.
    // parallaxScale enlarges the subject exactly like the wallpaper behind it, so
    // the two stay aligned while the wallpaper's edges are kept off screen.
    property bool parallaxEnabled: false
    property real parallaxX: 0
    property real parallaxY: 0
    property real parallaxScale: 1
    // Depth of the subject: 1.0 once the plate hides it in the wallpaper, the
    // wallpaper's depth before that (set by Background.qml)
    property real subjectDepth: 1
    Behavior on subjectDepth { NumberAnimation { duration: 600; easing.type: Easing.InOutQuad } }
    // The clock is behind the subject, so it never moves more than the subject
    // ("layers.clock" in the parallax config; off by default: the time stays put)
    property bool clockMoves: false
    readonly property real clockDepth: !root.clockMoves ? 0 : cutoutImage.visible ? Math.min(0.6, root.subjectDepth) : 0.6

    // Background plate: the wallpaper with the subject painted over (RGBA overlay,
    // scripts/depth_plate.py), so the moving subject leaves no ghost behind.
    readonly property string platePath: root.wallHash ? `${root.cutoutDir}/${root.wallHash}.plate.png` : ""
    property bool plateReady: false
    readonly property bool plateVisible: root.parallaxEnabled && root.plateReady && cutoutImage.visible
        && cutoutImage.status === Image.Ready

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

    // Areas the clock keeps clear of (set by Background.qml): the HUD's widget
    // columns on the left and right, and the frame margins.
    property real avoidLeft: 20
    property real avoidRight: 20
    property real avoidTop: 20
    property real avoidBottom: 20
    // Rects of the visible widgets ({x, y, w, h}, this item's coordinates). Their
    // sizes change (lyrics, to-dos): the clock only moves when one reaches it.
    property var avoidRects: []
    onAvoidRectsChanged: {
        if (root.placement && root.rectHitsWidget(root.targetX, root.targetY, clockContainer.width, clockContainer.height)) {
            root.placement = null;
            root.updatePosition();
        }
    }

    function rectHitsWidget(x: real, y: real, w: real, h: real): bool {
        for (const r of root.avoidRects)
            if (x < r.x + r.w && x + w > r.x && y < r.y + r.h && y + h > r.y)
                return true;
        return false;
    }

    // "auto" placement (see placeAuto): the clock goes where it stays readable.
    // In front of the subject when there is no room behind it.
    property bool clockInFront: false
    // Relative luminance of the wallpaper behind the clock (-1: unknown).
    property real clockBgLum: -1
    // True when the text had to switch to a darker tone than the palette's own
    // (for the shadow, which then becomes a light glow).
    readonly property bool clockAltColours: root.luminance(root.tone("m3primary")) < root.luminance(Colours.palette.m3primary) - 0.05

    // Palette colour for the clock's text: the style's own colour if it reads
    // (3:1, large text), else the most readable tone of the same colour family
    // (its container and "on" tones), so the clock keeps the theme's hue.
    function tone(name: string): color {
        const p = Colours.palette;
        const own = p[name];
        if (root.clockBgLum < 0 || root.contrast(root.luminance(own), root.clockBgLum) >= 3)
            return own;
        const family = ({
            m3primary: ["m3primaryContainer", "m3onPrimaryContainer", "m3onPrimary", "m3inversePrimary"],
            m3secondary: ["m3secondaryContainer", "m3onSecondaryContainer", "m3onSecondary"],
            m3tertiary: ["m3tertiaryContainer", "m3onTertiaryContainer", "m3onTertiary"],
            m3onSurface: ["m3surface", "m3inverseSurface", "m3inverseOnSurface"]
        })[name] ?? [];
        let best = own, bestC = root.contrast(root.luminance(own), root.clockBgLum);
        for (const n of family) {
            const c = p[n];
            if (c === undefined)
                continue;
            const k = root.contrast(root.luminance(c), root.clockBgLum);
            if (k > bestC + 0.2) {
                best = c;
                bestC = k;
            }
        }
        return best;
    }

    function luminance(c: color): real {
        const lin = v => v <= 0.04045 ? v / 12.92 : Math.pow((v + 0.055) / 1.055, 2.4);
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b);
    }

    function contrast(a: real, b: real): real {
        return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
    }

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
        root.plateReady = false;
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
                // Cached by an older version: add the placement grid (a second, no AI).
                if ((data?.version ?? 1) < 2)
                    root.upgradeAnalysis();
            } catch (e) {
                root.analysisData = null;
                root.analysisExists = false;
            }
            root.placement = null;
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

    function upgradeAnalysis(): void {
        if (analyseProc.running || analyseProc.triedFor === root.jsonPath || root.previewing)
            return;
        analyseProc.triedFor = root.jsonPath;
        analyseProc.command = [
            root.rembgPython,
            `${Quickshell.shellDir}/scripts/depth_analyse.py`,
            root.cutoutPath,
            root.jsonPath,
            root.wallpaperPath
        ];
        analyseProc.running = true;
    }

    Process {
        id: analyseProc

        property string triedFor: ""

        onExited: jsonFile.reload()
    }

    onCutoutReadyChanged: root.updatePlate()
    onParallaxEnabledChanged: root.updatePlate()

    // Make the plate for the current cutout if it is missing (cutouts cached
    // before parallax existed); depth_plate.py returns at once if it is there.
    function updatePlate(): void {
        if (!root.parallaxEnabled || !root.cutoutReady || root.plateReady || plateProc.running || root.previewing)
            return;
        plateProc.plateFor = root.platePath;
        plateProc.command = [
            root.rembgPython,
            `${Quickshell.shellDir}/scripts/depth_plate.py`,
            root.wallpaperPath,
            root.cutoutPath,
            root.platePath
        ];
        plateProc.running = true;
    }

    Process {
        id: plateProc

        property string plateFor: ""

        onExited: code => {
            if (plateFor !== root.platePath)
                Qt.callLater(root.updatePlate);  // the wallpaper changed meanwhile
            else if (code === 0 && root.cutoutReady)
                root.plateReady = true;
            // else: failed for this wallpaper; the subject then just moves with it
        }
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

        root.clockInFront = false;
        if (!root.clockEnabled || !root.depthEffectEnabled || root.depthMode === "fixed" || !root.cutoutReady || !root.analysisData?.valid) {
            root.targetX = defaultX;
            root.targetY = defaultY;
            root.clockBgLum = -1;
            return;
        }
        if (root.depthMode !== "auto" || !root.analysisData?.grid?.lum)
            root.clockBgLum = -1;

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

        if (root.depthMode === "auto" && data.grid?.lum) {
            root.placeAuto(data, screenW, screenH, clockW, clockH, scale, dx, dy);
            return;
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

    // ---------------------------------------------------------------
    // "auto" placement from the analysis grid (scripts/depth_analyse.py)
    // ---------------------------------------------------------------
    // Last result, reused while nothing that matters changed (the time's width
    // changes every minute; the clock must not wander with it).
    property var placement: null
    property var gridCache: null
    // The search takes a few dozen ms: it runs once things settle (startup, bar,
    // widgets and clock size all change in quick succession), not on every change.
    property bool searchNow: false

    Timer {
        id: placeTimer

        interval: 150
        onTriggered: {
            root.searchNow = true;
            root.updatePosition();
            root.searchNow = false;
        }
    }

    // Decoded grid with summed-area tables, per analysis.
    function gridTables(data: var): var {
        if (root.gridCache && root.gridCache.data === data)
            return root.gridCache;
        const g = data.grid;
        const gw = g.w, gh = g.h, n = gw * gh;
        const byte = (str, i) => parseInt(str.substr(i * 2, 2), 16) / 255;
        const W = gw + 1;
        const sat = () => new Float64Array(W * (gh + 1));
        const A = sat(), V = sat(), L = sat(), P = sat(), P2 = sat(), LA = sat();
        for (let y = 0; y < gh; y++) {
            for (let x = 0; x < gw; x++) {
                const i = y * gw + x;
                const a = byte(g.alpha, i);
                const lum = byte(g.lum, i);
                const light = Math.cbrt(lum);
                const spread = byte(g.spread, i) * 0.25;
                const v = 1 - a;
                const vals = [a, v, v * lum, v * light, v * (light * light + spread * spread), lum];
                const tabs = [A, V, L, P, P2, LA];
                const o = (y + 1) * W + (x + 1);
                for (let k = 0; k < 6; k++)
                    tabs[k][o] = vals[k] + tabs[k][o - 1] + tabs[k][o - W] - tabs[k][o - W - 1];
            }
        }
        root.gridCache = { data, gw, gh, W, A, V, L, P, P2, LA };
        return root.gridCache;
    }

    // Text parts of the current clock style, relative to the clock: the time (the
    // biggest text) and the others (date...).
    function clockParts(): var {
        const col = layoutLoader.item;
        if (!col)
            return null;
        let time = null;
        const texts = [];
        for (let i = 0; i < col.children.length; i++) {
            const c = col.children[i];
            if (!c.visible || c.font === undefined || c.implicitWidth <= 0)
                continue;
            const rect = {
                x: layoutLoader.x + col.x + c.x, y: layoutLoader.y + col.y + c.y,
                w: c.implicitWidth, h: c.implicitHeight, size: c.font.pixelSize
            };
            texts.push(rect);
            if (!time || rect.size > time.size)
                time = rect;
        }
        if (!time)
            return null;
        return { time, others: texts.filter(t => t !== time) };
    }

    function placeAuto(data: var, screenW: real, screenH: real, clockW: real, clockH: real, scale: real, dx: real, dy: real): void {
        const parts = root.clockParts();
        if (!parts)
            return;
        const key = [root.jsonPath, screenW, screenH, root.clockStyle, root.clockSize,
                     root.avoidLeft, root.avoidRight, root.avoidTop, root.avoidBottom].join("|");
        // Widgets are fixed for this search: a later change re-runs it only if it hits the clock.
        const prev = root.placement;
        if (prev && prev.key === key && Math.abs(prev.w - clockW) < clockW * 0.1 && Math.abs(prev.h - clockH) < clockH * 0.1) {
            root.applyPlacement(prev, screenW, screenH, clockW, clockH);
            return;
        }

        if (!root.searchNow) {
            placeTimer.restart();
            return;
        }

        const t = root.gridTables(data);
        const imgW = data.image_width || screenW, imgH = data.image_height || screenH;
        // Screen rect -> grid cells (the wallpaper is cropped to the screen).
        const cellsX = sx => Math.max(0, Math.min(t.gw, (sx - dx) / (imgW * scale) * t.gw));
        const cellsY = sy => Math.max(0, Math.min(t.gh, (sy - dy) / (imgH * scale) * t.gh));
        const sum = (tab, x0, y0, x1, y1) => tab[y1 * t.W + x1] - tab[y0 * t.W + x1] - tab[y1 * t.W + x0] + tab[y0 * t.W + x0];
        function stats(x, y, w, h) {
            let x0 = Math.floor(cellsX(x)), x1 = Math.ceil(cellsX(x + w));
            let y0 = Math.floor(cellsY(y)), y1 = Math.ceil(cellsY(y + h));
            if (x1 <= x0) x1 = Math.min(t.gw, x0 + 1), x0 = x1 - 1;
            if (y1 <= y0) y1 = Math.min(t.gh, y0 + 1), y0 = y1 - 1;
            const n = (x1 - x0) * (y1 - y0);
            const vis = sum(t.V, x0, y0, x1, y1);
            const lum = vis > 0.01 ? sum(t.L, x0, y0, x1, y1) / vis : 0;
            const l = vis > 0.01 ? sum(t.P, x0, y0, x1, y1) / vis : 0;
            const l2 = vis > 0.01 ? sum(t.P2, x0, y0, x1, y1) / vis : 0;
            return { occ: sum(t.A, x0, y0, x1, y1) / n, lum, lumAll: sum(t.LA, x0, y0, x1, y1) / n,
                     spread: Math.sqrt(Math.max(0, l2 - l * l)) };
        }

        // Where the glyphs are: digits fill roughly 20-80% of the time's line;
        // the upper 60% of the digits must stay visible, the subject may only
        // cover their lower part (the "depth" look).
        const tm = parts.time;
        const glyphTop = tm.y + tm.h * 0.2, glyphH = tm.h * 0.6;
        const headX = data.top_x * imgW * scale + dx, headY = data.top_y * imgH * scale + dy;
        const hasSubject = (data.subject_width ?? 0) > 0;

        const margin = 20;
        let minX = Math.max(margin, root.avoidLeft), maxX = screenW - Math.max(margin, root.avoidRight) - clockW;
        if (maxX < minX) { minX = margin; maxX = screenW - margin - clockW; }
        const minY = Math.max(margin, root.avoidTop), maxY = screenH - Math.max(margin, root.avoidBottom) - clockH;
        const midX = (minX + maxX) / 2, spanX = Math.max(1, maxX - minX);
        // One grid cell: finer steps can't tell positions apart.
        const step = Math.max(8, Math.round(imgW * scale / t.gw));
        // If the widgets leave no room at all for the clock, they are ignored.
        let widgets = false;
        for (let y = minY; y <= maxY && !widgets; y += step)
            for (let x = minX; x <= maxX && !widgets; x += step)
                widgets = !root.rectHitsWidget(x, y, clockW, clockH);

        const DARK = 0.03, LIGHT = 0.7;  // luminance of the palette's darkest and lightest text tones
        // Characters of the time, roughly equal widths: each must stay readable.
        const chars = Math.max(1, root.timeText.replace(/ /g, "").length);
        const charW = tm.w / chars;
        let best = null, bestFront = null;
        for (let y = minY; y <= maxY; y += step) {
            for (let x = minX; x <= maxX; x += step) {
                if (widgets && root.rectHitsWidget(x, y, clockW, clockH))
                    continue;
                const time = stats(x + tm.x, y + glyphTop, tm.w, glyphH);
                let othersOcc = 0;
                for (const o of parts.others)
                    othersOcc = Math.max(othersOcc, stats(x + o.x, y + o.y + o.h * 0.15, o.w, o.h * 0.7).occ);
                const bg = stats(x, y, clockW, clockH);
                const cBest = Math.max(root.contrast(DARK, bg.lum), root.contrast(LIGHT, bg.lum));
                // The worst character: its upper part (what makes it readable) and all
                // of it; only worth checking where the rest could pass.
                let charTop = 0, charAll = 0;
                if (time.occ > 0 && time.occ <= 0.2 && othersOcc <= 0.03) {
                    for (let c = 0; c < chars; c++) {
                        charTop = Math.max(charTop, stats(x + tm.x + c * charW, y + glyphTop, charW, glyphH * 0.6).occ);
                        charAll = Math.max(charAll, stats(x + tm.x + c * charW, y + glyphTop, charW, glyphH).occ);
                    }
                }

                const cx = x + clockW / 2;
                let pos = -0.25 * (y - minY) / Math.max(1, screenH) - 0.3 * Math.abs(cx - midX) / spanX;
                const legible = Math.min(1, (cBest - 3) / 4) * 0.3 - 1.6 * bg.spread;

                // Behind the subject: the date clear, every character's upper part
                // visible (85%+), at most a fifth of the time covered, readable colours possible.
                if (othersOcc <= 0.03 && time.occ <= 0.2 && charTop <= 0.15 && charAll <= 0.25 && cBest >= 3) {
                    let score = legible + pos;
                    if (hasSubject) {
                        // the iOS look: about a tenth of the digits behind the subject, near its head
                        score += 0.5 * Math.max(0, 1 - Math.abs(time.occ - 0.1) / 0.1);
                        score -= 0.25 * Math.hypot(cx - headX, y + glyphTop + glyphH - headY) / screenH;
                    }
                    if (!best || score > best.score)
                        best = { x, y, score, lum: bg.lum, front: false };
                }
                // In front of the subject: only if nothing fits behind. Cover as little
                // of it as possible, and keep to the top or bottom edge, away from the
                // middle of the screen where faces usually are.
                const cover = Math.max(time.occ, othersOcc, bg.occ);
                // In front, what is behind the text is the subject too: whole-box luminance.
                const frontLum = cover > 0.02 ? bg.lumAll : bg.lum;
                const edge = Math.abs(y + clockH / 2 - screenH / 2) / (screenH / 2);
                const fscore = legible - 0.3 * Math.abs(cx - midX) / spanX - 1.0 * cover + 0.6 * edge;
                if (!bestFront || fscore > bestFront.score)
                    bestFront = { x, y, score: fscore, lum: frontLum, front: cover > 0.02 };
            }
        }
        const chosen = best ?? bestFront;
        if (!chosen)
            return;
        root.placement = { key, w: clockW, h: clockH, x: chosen.x, y: chosen.y, lum: chosen.lum, front: chosen.front };
        root.applyPlacement(root.placement, screenW, screenH, clockW, clockH);
    }

    function applyPlacement(p: var, screenW: real, screenH: real, clockW: real, clockH: real): void {
        // Keep the clock's centre where it was placed when its width changes a little.
        const cx = p.x + p.w / 2, cy = p.y + p.h / 2;
        root.targetX = Math.round(Math.max(20, Math.min(screenW - clockW - 20, cx - clockW / 2)));
        root.targetY = Math.round(Math.max(20, Math.min(screenH - clockH - 20, cy - clockH / 2)));
        root.clockBgLum = p.lum;
        root.clockInFront = p.front;
    }

    onWidthChanged: updatePosition()
    onHeightChanged: updatePosition()
    onAvoidLeftChanged: updatePosition()
    onAvoidRightChanged: updatePosition()

    // -------------------------------------------------------------
    // LAYER 2: THE CLOCK (5 MODULAR STYLES)
    // -------------------------------------------------------------
    Item {
        id: clockContainer

        // Above the cut-out subject only when "auto" found no room behind it.
        z: root.clockInFront ? 1 : 0
        visible: root.clockEnabled
        implicitWidth: layoutLoader.item ? layoutLoader.item.implicitWidth : (root.width * 0.4)
        implicitHeight: layoutLoader.item ? layoutLoader.item.implicitHeight : (root.height * 0.3)
        width: implicitWidth
        height: implicitHeight
        onImplicitWidthChanged: root.updatePosition()
        onImplicitHeightChanged: root.updatePosition()

        x: root.targetX
        y: root.targetY
        transform: Translate {
            x: root.parallaxX * root.clockDepth
            y: root.parallaxY * root.clockDepth
        }

        Behavior on x { Anim { type: Anim.DefaultSpatial } }
        Behavior on y { Anim { type: Anim.DefaultSpatial } }

        // A soft shadow (a glow for dark text) keeps the edges readable on detail.
        layer.enabled: true
        layer.effect: MultiEffect {
            shadowEnabled: true
            shadowColor: root.clockAltColours ? Qt.rgba(1, 1, 1, 0.35) : Qt.rgba(0, 0, 0, 0.45)
            shadowBlur: 0.6
            shadowVerticalOffset: 1
        }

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
                    color: root.tone("m3primary")
                    opacity: 0.95
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.timeText
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale)).weight(Font.Black).build()
                    color: root.tone("m3primary")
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
                    color: root.tone("m3tertiary")
                    opacity: 0.9
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: `[ ${root.timeText} ]`
                    font: Tokens.font.mono.size(Math.round(root.height * root.sizeScale * 0.92)).weight(Font.Bold).build()
                    color: root.tone("m3primary")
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
                    color: root.tone("m3onSurface")
                    opacity: 0.88
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: Time.date.toLocaleDateString(Qt.locale("en_US"), "MMMM d, yyyy").toUpperCase()
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 0.12)).weight(Font.Light).build()
                    color: root.tone("m3primary")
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
                    color: root.tone("m3secondary")
                    opacity: 0.95
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.timeText
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale)).weight(Font.ExtraBold).build()
                    color: root.tone("m3primary")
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
                    color: root.tone("m3tertiary")
                }

                StyledText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.timeText
                    font: Tokens.font.clock.size(Math.round(root.height * root.sizeScale * 1.05)).weight(Font.Black).build()
                    color: root.tone("m3primary")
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
        transform: [
            Scale {
                origin.x: cutoutImage.width / 2
                origin.y: cutoutImage.height / 2
                xScale: root.parallaxScale
                yScale: root.parallaxScale
            },
            Translate {
                x: root.parallaxX * root.subjectDepth
                y: root.parallaxY * root.subjectDepth
            }
        ]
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
