# Caelestia Desktop HUD

Borderless, Material You–synced desktop widgets, an iOS-style AI depth-effect clock, live synced lyrics, and animated companions for **[Caelestia Shell](https://github.com/caelestia-dots/shell)** (Quickshell + Hyprland).

![Caelestia Desktop HUD Demo](assets/demo.gif)

> **[▶ Watch full 1080p MP4 recording (with audio)](assets/demo.mp4)** · [Static screenshot](preview.jpg)

## Features

- **Material You Theme Sync** — Every widget uses Caelestia's  `Colours.palette` (`m3primary`, `m3onSurface`, `m3onSurfaceVariant`, `m3tertiaryContainer`) with smooth `CAnim` transitions whenever you change wallpapers.
- **Depth-Effect Clock (`DepthClock.qml`)**
  - Layers the wallpaper subject in front of the desktop clock using `rembg` (`birefnet-general` by default, or `u2net` / `isnet-anime` / `bria-rmbg`).
  - Smart placement algorithm (`depth_analyse.py`) positions the clock cleanly around the subject (`auto`, `random`, or `fixed`), with 5 clock styles (`ios`, `cyberpunk`, `minimal`, `kanji`, `neon`) and 5 sizes (`mini`, `compact`, `standard`, `large`, `huge`).
  - On-demand `systemd --user` preload service (`CPUQuota=60%`, `MemoryMax=3G`) — processes wallpaper changes only, bounds cutout generation to 2048 px per side, and limits retries after repeated failures.
- **Left Column Widgets (`x=110`, `width=380`)**
  - **Weather (`DesktopWeather.qml`)**: Current temp, conditions, feels-like, humidity & 4-day forecast from **Caelestia's own Weather service**, so the city and units from `shell.json` (`services.weatherLocation`, `services.weatherUnits`) apply. Plus Caelestia's session animated mascot.
  - **To Do (`DesktopTodo.qml`)**: Your **GitLab To-Do list** (mentions, review requests, assignments, ...) via `glab`, refreshed every 2 min. Click an item to open it in the browser.
  - **Live Synced Lyrics (`DesktopLyrics.qml`)**: Connects directly to Caelestia's `Lyrics` service (LRCLIB / NetEase) and scrolls synced lyrics above the player.
  - **Now Playing (`DesktopNowPlaying.qml`)**: MPRIS integration (`Players.active`), round album art, clickable **Previous / Play-Pause / Next / Lyrics toggle** controls, beat-synced **Bongo Cat** when playing, plus **ShigurePls / konataPls** (from 7TV) dancing directly on the *NOW PLAYING* underline and alternating randomly on track change or lyrics toggle. The mascots dance at the track's tempo (Caelestia's beat tracker, which runs only while music plays): each mascot has the BPM its animation is drawn at (`bpm` in `danceMascot.mascots`), and the speed is folded by octaves into ~0.7–1.4× so slow songs get double-time steps instead of slow motion. Without Caelestia's beat tracker, all animations play at normal speed.
- **Falling Snow (`DesktopSnow.qml`)**: Toggle with the snowflake button in the top-right corner. Two depth layers of flakes drift over the wallpaper and the depth-clock cutout, under the widgets. The state is remembered (`~/.local/state/caelestia/desktop-hud-state.json`) and shared by all monitors; when switched off, the flakes in the air fall out and the particle system stops completely.
- **Right Column Widgets (`rightMargin=50`)**
  - **Updates (`DesktopUpdates.qml`, optional)**: Pending updates for the running kernel's package, Caelestia Shell / CLI and Quickshell, plus the total count of repo and AUR updates. Flags `-git` packages with new upstream commits, a Quickshell build older than the installed Qt ("rebuild for Qt x.y"), and a kernel upgraded since boot ("reboot"). Checked every 30 min by `scripts/updates_hud.py` without root (`checkupdates` from `pacman-contrib`, `paru -Qua` / `yay -Qua`); click the header to check now. Arch-based systems only; hidden on screens too short to fit it under the snow button. Track more packages with `"updates": {"packages": ["..."]}` in `desktop-hud.json`.
  - **System Monitor (`DesktopSystem.qml`, optional)**: CPU, RAM, GPU load (with GPU temperature) and VRAM (AMD via `/sys`, NVIDIA via `nvidia-smi`; a sleeping laptop dGPU is shown as "asleep" and never woken up), Disk, Temperature bars + network throughput (`↓ / ↑`) and uptime, read straight from `/proc` and `/sys` (hottest thermal zone / hwmon sensor; 2s refresh).
  - **GitLab Activity (`GitlabActivity.qml`)**: 16-week contribution heatmap, yearly total, longest streak, projects / open MRs / pending reviews / assigned issues, and recent activity, via `glab api` (events API), refreshed every 10 min with an offline cache (`~/.cache/caelestia/gitlab_activity.json`). Click the header to open your profile.

---

## Prerequisites

- Working **[Caelestia Shell](https://github.com/caelestia-dots/shell)** **2.5.0** install — either the `caelestia-shell` package (`/etc/xdg/quickshell/caelestia`) or a user copy at `~/.config/quickshell/caelestia`
- `quickshell`, `python3`, `curl`
- `pacman-contrib` (`checkupdates`) and `paru` or `yay` for the Updates widget
- **Recommended:**
  - `ttf-rubik` (or Rubik font installed)
  - `glab` ([GitLab CLI](https://gitlab.com/gitlab-org/cli)) authenticated via `glab auth login` (for the To Do and GitLab widgets)
  - `playerctl` / MPRIS-compatible music player (Feishin, Spotify, mpv-mpris, etc.)

---

## Installation

```bash
git clone https://github.com/atheon006/caelestia-desktop-hud.git
cd caelestia-desktop-hud
./install.sh
```

### Installer Options

```bash
# Use the lighter/faster u2net model instead of birefnet-general (~170 MB vs ~928 MB)
./install.sh --model u2net

# Install widgets only (skip Python rembg venv, AI model download, and depth service)
./install.sh --no-depth
```

`install.sh` automatically backs up your existing `~/.config/quickshell/caelestia/modules/background/` and `~/.config/caelestia/shell.json` before copying anything, so you can revert anytime with:

```bash
./uninstall.sh
```

### Packaged Caelestia (`caelestia-shell` from pacman/AUR)

Quickshell has no overlay mechanism: a config is used as a whole. If Caelestia is only installed system-wide, the installer copies `/etc/xdg/quickshell/caelestia` to `~/.config/quickshell/caelestia` and installs the HUD into that copy. The copy **shadows the package**, so after upgrading `caelestia-shell` the shell keeps running the old copy. Re-running `./install.sh` detects this and tells you; refresh the copy with:

```bash
./uninstall.sh --remove-seeded-config && ./install.sh
```

`modules/background/Background.qml` replaces Caelestia's own file and is based on the **2.5.0** version; other Caelestia versions may need it re-synced.

---

## Configuration & Customization

### Depth Clock (`~/.config/caelestia/desktop-hud.json`)

```json
{
  "depthClock": {
    "enabled": true,
    "depthEffect": true,
    "mode": "auto",
    "style": "ios",
    "size": "mini",
    "model": "birefnet-general"
  }
}
```

Changes apply live. The settings live in their own file because Caelestia 2.5.0 validates `shell.json` and warns about unknown options; the installer moves a `background.depthClock` block left by older HUD versions into this file. In `shell.json` the installer only sets `background.desktopClock.enabled: false` (the depth clock replaces Caelestia's clock) and `background.wallpaperEnabled: true` if unset. The depth effect needs Caelestia to draw the wallpaper (`wallpaperEnabled: true`).

- `style`: `"ios"`, `"cyberpunk"`, `"minimal"`, `"kanji"`, `"neon"`
- `size`: `"mini"`, `"compact"`, `"standard"`, `"large"`, `"huge"`
- `mode`: `"auto"`, `"random"`, `"fixed"`
- `model`: `"birefnet-general"`, `"u2net"`, `"isnet-anime"`, `"isnet-general-use"`, `"bria-rmbg"`, `"silueta"` (re-run `./install.sh --model <name>` to pre-download a new one, or let the first cutout download it)

Wallpapers previewed in Caelestia's wallpaper picker use an existing cutout if there is one, but never start a new (CPU-heavy) generation; only the wallpaper you actually apply does.

### Optional Widgets (`~/.config/caelestia/desktop-hud.json`)

```json
{
  "widgets": {
    "system": true,
    "updates": true
  }
}
```

Set a widget to `false` to turn it off; changes apply live. A disabled widget is not just hidden: its polling stops too (`sys_metrics.py` every 2 s for System, the package check every 30 min for Updates). Missing keys mean enabled; the installer adds both as `true` and never overrides your choice. With System off, Updates moves down to sit right above the GitLab activity.

### GitLab (To Do + Activity)

Both widgets use `glab` and whatever account it is logged in to; nothing else to configure:

```bash
glab auth login --hostname gitlab.example.com
```

The instance is `gitlab.host` in `~/.config/caelestia/desktop-hud.json`. The installer fills it in with the first host `glab auth status` shows as logged in (`--gitlab-host <host>` overrides that). Data is fetched by `scripts/gitlab_hud.py` (`todos` / `activity`); if a fetch fails, the widgets keep showing the last cache (`~/.cache/caelestia/gitlab_*.json`).

### Dancing Mascots, Language & Layout

- Mascot GIFs/WebPs live in `~/.config/quickshell/caelestia/assets/` (`shigurepls.webp`, `konatapls.gif`) and are listed in `danceMascot.mascots` inside `modules/background/Background.qml`. Drop more 7TV transparent `.webp`/`.gif` files there and add them to the array!
- All widget text is in English, and clock dates use the `en_US` locale (`Qt.locale("en_US")` in `DepthClock.qml`). The `kanji` clock style is intentionally Japanese. Weather condition names come from Caelestia's Weather service.
- The 12-hour clock setting of Caelestia is respected (AM/PM is shown).
- The widgets are drawn on every monitor that has Caelestia's background enabled.
- The layout adapts to the screen height (designed at 1920×1080, also tested on 1920×1200): the left column stacks weather and to-do from the top and pins Now Playing to the bottom; the right column (system monitor above GitLab activity) is pinned to the bottom as well. Widgets keep the same visible distance from Caelestia's frame on every side, measured from the bar's actual width on the left and from the border elsewhere (`hud.margin` in `Background.qml`: 50 px, or more if needed to stay clear of the band along the frame where Caelestia catches drag-to-open gestures on an empty workspace — it is as wide as the largest `dragThreshold` of the dashboard/launcher/session/sidebar panels in `shell.json`, and widgets inside it would not receive clicks).

---

## Tested on

| Component | Version |
|-----------|---------|
| **Distro** | CachyOS (Arch-based) |
| **Compositor** | Hyprland |
| **Shell** | Caelestia Shell 2.5.0 (`caelestia-shell` package) |
| **Quickshell** | 0.3.2 |
| **Displays** | 1920×1200 (16:10) + 3840×2160 @1.5 (16:9) |
| **Qt** | 6.12.x |

---

## Credits

- Built on top of **[Caelestia Shell](https://github.com/caelestia-dots/shell)**
- Depth cutout powered by **[rembg](https://github.com/danielgatis/rembg)**
- Dancing mascots from **[7TV](https://7tv.app/emotes)**:
  - [ShigurePls](https://7tv.app/emotes/01HBCFJVK0000ECTPKPBM88H60)
  - [konataPls](https://7tv.app/emotes/01FKX0KY6G0004X8QJ9S80KCRD)
