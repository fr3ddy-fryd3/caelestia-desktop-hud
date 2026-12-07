# Caelestia Desktop HUD

Borderless, Material You–synced desktop widgets for **[Caelestia Shell](https://github.com/caelestia-dots/shell) 2.5.0** (Quickshell + Hyprland): an iOS-style AI depth-effect clock, depth parallax, GitLab To-Do and activity, weather, live synced lyrics, a player with seeking, beat-synced dancing mascots, falling snow, and optional system and update monitors.

This is a fork of **[atheon006/caelestia-desktop-hud](https://github.com/atheon006/caelestia-desktop-hud)**, ported to Caelestia 2.5.0 and reworked: see [What's different from the original](#whats-different-from-the-original).

![Caelestia Desktop HUD Demo](assets/demo.gif)

> Demo from the original project — this fork's widgets differ (GitLab instead of GitHub, no agenda, snow, updates). **[▶ Full 1080p MP4 recording (with audio)](assets/demo.mp4)** · [Static screenshot](preview.jpg)

## Features

- **Material You Theme Sync** — Every widget uses Caelestia's `Colours.palette` with smooth `CAnim` transitions whenever you change wallpapers.
- **Depth-Effect Clock (`DepthClock.qml`)**
  - Layers the wallpaper subject in front of the desktop clock using `rembg` (`birefnet-general` by default, or `u2net` / `isnet-anime` / `bria-rmbg`, ...).
  - Smart placement (`depth_analyse.py`) positions the clock around the subject (`auto`, `random`, or `fixed`), with 5 styles (`ios`, `cyberpunk`, `minimal`, `kanji`, `neon`) and 5 sizes (`mini` … `huge`).
  - Cutouts are generated only for the wallpaper you apply (never for picker previews), by an on-demand `systemd --user` service (`CPUQuota=60%`, `MemoryMax=10G` for the BiRefNet models, images bounded to 2048 px, limited retries).
- **Left column**
  - **Weather (`DesktopWeather.qml`)**: Current temperature, conditions, feels-like, humidity and a 4-day forecast from **Caelestia's own Weather service**, so the city and units from `shell.json` apply. Plus Caelestia's animated session mascot.
  - **To Do (`DesktopTodo.qml`)**: Your **GitLab To-Do list** (mentions, review requests, assignments, ...) via `glab`, refreshed every 2 min. Click an item to open it in the browser.
  - **Live Synced Lyrics (`DesktopLyrics.qml`)**: Caelestia's `Lyrics` service (LRCLIB / NetEase), scrolling above the player; hidden when the track has no lyrics.
  - **Now Playing (`DesktopNowPlaying.qml`)**: MPRIS (`Players.active`), round album art, **Previous / Play-Pause / Next / Lyrics** buttons and a **click/drag-to-seek** progress bar. A beat-synced **Bongo Cat** plays along, and **ShigurePls / konataPls** (from 7TV) dance on the *NOW PLAYING* underline **at the track's tempo**.
- **Right column** (pinned to the bottom)
  - **Updates (`DesktopUpdates.qml`, optional)**: Pending updates for the running kernel, Caelestia Shell / CLI and Quickshell, plus the total of repo and AUR updates; flags new commits of `-git` packages, a Quickshell build older than the installed Qt ("rebuild for Qt x.y"), and a kernel upgraded since boot. Arch-based systems only.
  - **System Monitor (`DesktopSystem.qml`, optional)**: CPU, RAM, GPU load and VRAM, disk and temperature bars, network throughput and uptime.
  - **GitLab Activity (`GitlabActivity.qml`)**: 16-week contribution heatmap, yearly total, longest streak, projects / open MRs / pending reviews / assigned issues, and recent activity. Click the header to open your profile.
- **Depth Parallax** — The scene reacts to the cursor and to workspace switches in depth: the wallpaper, the far snow, the AI-cut-out subject and the near snow each move by a different amount, while the widgets (and by default the clock) stay put; each layer can be switched on or off. The subject leaves no ghost behind: an inpainted background plate covers it in the wallpaper.
- **Falling Snow (`DesktopSnow.qml`)** — Toggle with the snowflake button in the top-right corner. Two layers of flakes: small slow ones **behind** the clock and the subject, bigger faster ones **in front** of it, all under the widgets. The state is remembered and shared by all monitors; when switched off, the flakes in the air fall out and the particle system stops.
- **Adaptive layout** — Works on 16:9 and 16:10 alike and on every monitor; widgets keep equal distances from Caelestia's bar and border (see [Layout](#layout)).

---

## What's different from the original

- **Caelestia 2.5.0**: `Background.qml` synced with 2.5.0; HUD settings moved out of `shell.json` (2.5.0 validates it) into `~/.config/caelestia/desktop-hud.json`; works with the packaged `caelestia-shell` (see [Packaged Caelestia](#packaged-caelestia-caelestia-shell-from-pacmanaur)).
- **GitLab instead of GitHub**: To Do shows the GitLab To-Do list, the activity widget uses the GitLab events API, both through `glab` (self-hosted instances supported).
- **Removed**: the agenda widget (no data source) and the wttr.in weather fetcher (replaced by Caelestia's Weather service).
- **New**: depth parallax, player seeking, BPM-synced mascots, two-layer falling snow, Updates widget, GPU/VRAM in the system monitor, optional widgets.
- **Fixes**: widgets inside Caelestia's edge-gesture band never got clicks; rembg ran before the config loaded, while disabled and for wallpaper previews; a `sess_options` typo made rembg ignore its thread limits; several monitors corrupted shared cache files; lyrics of the previous song stayed when the next one had none; the installer left two shells running with the packaged Caelestia.
- **English**: all UI text, comments and docs (the original was partly French).

---

## Prerequisites

- **[Caelestia Shell](https://github.com/caelestia-dots/shell) 2.5.0** — either the `caelestia-shell` package (`/etc/xdg/quickshell/caelestia`) or a user copy at `~/.config/quickshell/caelestia`
- `quickshell`, `python3`
- **Recommended:**
  - `ttf-rubik` (Rubik font)
  - `glab` ([GitLab CLI](https://gitlab.com/gitlab-org/cli)), logged in with `glab auth login` — for the To Do and GitLab widgets
  - `pacman-contrib` (`checkupdates`) and `paru` or `yay` — for the Updates widget
  - An MPRIS-compatible music player (Feishin, Spotify, mpv-mpris, ...)

---

## Installation

```bash
git clone https://github.com/fr3ddy-fryd3/caelestia-desktop-hud.git
cd caelestia-desktop-hud
./install.sh
```

The installer restarts the shell for you when it runs inside a Wayland session. To restart it yourself, keep it detached from the terminal (without `-d` it dies when the terminal is closed):

```bash
caelestia shell -r -d
```

### Installer Options

```bash
# Lighter/faster model instead of birefnet-general (~170 MB vs ~928 MB)
./install.sh --model u2net

# Widgets only: skip the Python rembg venv, the model download and the depth service
./install.sh --no-depth

# GitLab instance for the To Do / activity widgets (default: the host glab is logged in to)
./install.sh --gitlab-host gitlab.example.com

# Don't ask for confirmation
./install.sh -y
```

`install.sh` backs up the files it replaces (`modules/background/`, `shell.json`, `desktop-hud.json`) before copying anything, so you can revert anytime with:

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

## Configuration

All HUD settings live in **`~/.config/caelestia/desktop-hud.json`** and apply live. They are kept out of `shell.json` because Caelestia 2.5.0 validates it and warns about unknown options; the installer moves a `background.depthClock` block left by older HUD versions into this file. The installer adds missing keys with their defaults and keeps the values you set, except `depthClock.depthEffect` (follows `--no-depth`) and `depthClock.model` (with `--model`).

```json
{
  "depthClock": {
    "enabled": true,
    "depthEffect": true,
    "mode": "auto",
    "style": "ios",
    "size": "mini",
    "model": "birefnet-general",
    "pregenerate": true
  },
  "gitlab": {
    "host": "gitlab.com"
  },
  "widgets": {
    "system": true,
    "updates": true
  },
  "updates": {
    "packages": []
  },
  "parallax": {
    "enabled": true,
    "cursor": true,
    "workspaces": true,
    "strength": 1.0,
    "layers": {
      "wallpaper": true,
      "subject": true,
      "clock": false,
      "snow": true
    }
  }
}
```

In `shell.json` the installer only sets `background.desktopClock.enabled: false` (the depth clock replaces Caelestia's clock) and `background.wallpaperEnabled: true` if unset.

### Depth Clock (`depthClock`)

- `style`: `"ios"`, `"cyberpunk"`, `"minimal"`, `"kanji"`, `"neon"`
- `size`: `"mini"`, `"compact"`, `"standard"`, `"large"`, `"huge"`
- `mode`: `"auto"`, `"random"`, `"fixed"`
  - `"auto"` places the clock where it stays readable, for each screen with the clock's real size and the wallpaper's crop. The analysis of each cutout (`scripts/depth_analyse.py`, about a second) stores a coarse grid of where the subject is and how light and how busy the wallpaper is; the shell then looks for a spot that:
    - keeps clear of the widgets (each widget column counts as one block) and of the frame;
    - leaves the date fully visible and the upper part of every character of the time (the subject may cover at most a fifth of the time, from below: the iOS depth look, preferably close to the subject's head);
    - is calm and light or dark enough for the text.

    When there is no such spot behind the subject (a subject that fills the screen, a big 12-hour clock on a narrow screen), the clock goes **in front of** the subject, near the top or bottom edge and covering as little of it as possible.
  - The text colour follows the background: the style's own Material You colour when it reads (3:1 contrast), otherwise the most readable tone of the same colour (its container or "on" tones), with a soft shadow (a light glow for dark text).
  - The spot is kept while only the time's width changes; a widget that grows into the clock (lyrics, to-dos) moves it.
  - `"random"`: somewhere around the subject; `"fixed"`: top centre, always.
- `model`: any [rembg](https://github.com/danielgatis/rembg) model (re-run `./install.sh --model <name>` to pre-download a new one, or let the first cutout download it). Compared on anime wallpapers (2048 px, 2 CPU threads, once per wallpaper; the result is cached):

  | Model | Download | Time | Peak RAM | Result |
  |-------|----------|------|----------|--------|
  | `birefnet-general` (default) | 928 MB | ~35 s | ~8 GB | **Best**: only the subject, crisp edges, keeps small accessories |
  | `birefnet-general-lite` | 214 MB | ~20 s | ~7 GB | Crisp, but sometimes cuts out background objects too (a car) or drops small parts |
  | `birefnet-massive` | 928 MB | ~35 s | ~8 GB | Crisp, occasional holes in small details |
  | `isnet-anime` | 168 MB | ~5 s | ~1.2 GB | Good for anime on low-RAM machines; a slight halo at some edges |
  | `u2net` | 168 MB | ~3 s | ~0.8 GB | Fast; soft, semi-transparent edges |
  | `isnet-general-use` | 168 MB | ~5 s | ~1 GB | Picks up background structures on illustrations |

  The BiRefNet models need about 8 GB of free RAM while a cutout is made; on smaller machines use `isnet-anime` or `u2net`. Changing the model makes new cutouts (cached per model), the old ones stay in `~/.cache/caelestia/cutouts/`.
- `pregenerate` (default `true`): once the current wallpaper is done, the preload service prepares the cutout and the parallax plate for the rest of Caelestia's wallpaper folder (`paths.wallpaperDir` in `shell.json`) in the background, one wallpaper at a time, newest first, so switching wallpapers is instant. It is a one-off cost per wallpaper (with BiRefNet and LaMa about 1.5 min of CPU each, under the service's 60% CPU quota and low priority); new files are picked up within a couple of minutes, and the current wallpaper always goes first. `false`: only the current wallpaper is ever processed, so a new one takes a couple of minutes before the subject separates from the wallpaper.
- `depthEffect` (set by the installer: `false` with `--no-depth`, `true` otherwise) needs Caelestia to draw the wallpaper (`background.wallpaperEnabled: true` in `shell.json`).

### GitLab (`gitlab`)

Both GitLab widgets use `glab` and whatever account it is logged in to:

```bash
glab auth login --hostname gitlab.example.com
```

`gitlab.host` is the instance; the installer fills it in with the first host `glab auth status` shows as logged in (`--gitlab-host` overrides that). Data is fetched by `scripts/gitlab_hud.py` (`todos` every 2 min, `activity` every 10 min); if a fetch fails, the widgets keep showing the last cache (`~/.cache/caelestia/gitlab_*.json`).

### Parallax (`parallax`)

```json
{
  "parallax": {
    "enabled": true,
    "cursor": true,
    "workspaces": true,
    "strength": 1.0,
    "layers": {
      "wallpaper": true,
      "subject": true,
      "clock": false,
      "snow": true
    }
  }
}
```

The scene is split into depth layers; each moves by its depth times a common offset, the widgets don't move at all. `layers` picks which ones take part; a layer that doesn't stays put like the widgets:

| Layer | `layers` key | Default | Depth |
|-------|--------------|---------|-------|
| Wallpaper (+ background plate) | `wallpaper` | on | 0.3 |
| Far snow | `snow` | on | 0.5 |
| Clock | `clock` | **off** | 0.6 (never more than the subject, since it is behind it) |
| Cut-out subject | `subject` | on | 1.0 |
| Near snow | `snow` | on | 1.4 |

- With `subject` off, the subject moves together with the wallpaper and no background plate is made.
- With `wallpaper` off, the wallpaper is not enlarged (its edges can't show).

| Key | Default | Meaning |
|-----|---------|---------|
| `enabled` | `true` | Turns the whole effect on or off; off, every layer goes back to its place. |
| `cursor` | `true` | Follow the cursor across the whole monitor, bar and panels included. |
| `workspaces` | `true` | A short sway when the monitor switches workspace, in the direction of the switch. |
| `layers` | see above | Which layers move. |
| `strength` | `1.0` | Amplitude multiplier, `0`–`3`. `1.0` moves the subject up to ~24 px on a 1080p screen (scaled with the screen height); vertical movement is 60% of the horizontal one. |

All keys apply live; missing keys mean the default.

- **Cursor**: the position comes from Hyprland's request socket (`j/cursorpos`, no process per query), because the background surface itself doesn't receive the cursor over the bar, panels or Caelestia's edge-gesture band. It is polled only on a monitor whose desktop is visible (no windows on its workspace, no special workspace), at 30 Hz while the cursor moves and ~8 Hz while it is still. A cursor on another monitor leaves the scene where it is.
- **Smoothing**: the layers ease towards the target once per rendered frame (frame-rate independent) and stop updating once they get there.
- **Edges**: while it moves, the wallpaper is enlarged by ~2% so its edges never show; the subject is enlarged the same way to stay aligned with it.
- **Background plate**: the cut-out subject is also part of the wallpaper, so moving them apart would leave a ghost. For each cutout, `scripts/depth_plate.py` repaints the background behind the subject with **[LaMa](https://github.com/advimman/lama)** (large-mask inpainting, ~52M parameters, ONNX on the CPU): a pass over the whole image gives the structure behind the subject (horizon, ground, walls), then the band along the outline — the only part the parallax ever uncovers — is redone at full resolution in tiles. The fill is colour-matched to its surroundings and gets the wallpaper's own grain. It is saved as a transparent overlay next to the cutout (`~/.cache/caelestia/cutouts/<hash>.plate.png`), so the wallpaper keeps its full resolution. It takes about a minute of CPU (~1.3 GB RAM) once per wallpaper; the preload service makes it right after the cutout (and ahead of time for the whole wallpaper folder, see `depthClock.pregenerate`); until it is ready the subject moves together with the wallpaper.
- The installer downloads the LaMa model (~208 MB, `~/.local/share/caelestia-rembg/models/lama_fp32.onnx`). Without it a simpler colour fill is used; plates made that way are redone automatically once the model is there.
- **Without the depth effect** (`--no-depth`, `depthEffect: false`) the wallpaper, clock and snow layers still move.
- **Cost**: nothing while the layers are at rest; the cursor polling is about 1–5% of one CPU core while the desktop is visible.

### Optional Widgets (`widgets`)

Set `system` or `updates` to `false` to turn that widget off. A disabled widget is not just hidden: its polling stops too (`sys_metrics.py` every 2 s, the package check every 30 min). Missing keys mean enabled. With System off, Updates moves down to sit right above the GitLab activity.

### Updates (`updates`)

- Checked every 30 min by `scripts/updates_hud.py`, without root: `checkupdates` uses its own copy of the sync database, AUR updates come from `paru -Qua` / `yay -Qua`, new commits of tracked `-git` packages from `git ls-remote`. Click the header to check now.
- Tracked by default: the running kernel's package, `caelestia-shell`, `caelestia-cli`, `quickshell` / `quickshell-git`. Add more with `updates.packages`.
- "rebuild for Qt x.y" on Quickshell means Qt was upgraded after Quickshell was built (Quickshell then warns at every start). Rebuild it, e.g. `paru -S quickshell-git --rebuild`.
- Hidden on screens too short to fit it under the snow button.

### System Monitor

CPU, RAM, disk, the hottest thermal zone / hwmon sensor, network throughput and uptime come from `/proc` and `/sys` every 2 s. GPU load, temperature and VRAM are read from `/sys` for AMD (`amdgpu`) and from `nvidia-smi` for NVIDIA. A runtime-suspended laptop dGPU is shown as "asleep" and never woken up.

### Dancing Mascots

- Mascots live in `~/.config/quickshell/caelestia/assets/` (`shigurepls.webp`, `konatapls.gif`) and are listed in `danceMascot.mascots` in `modules/background/Background.qml`; one is picked at random on track change or lyrics toggle. Drop more transparent 7TV `.webp`/`.gif` files there and add them to the array.
- Each entry has the `bpm` its animation is drawn at (both bundled ones: ~157). The playback speed is the track's BPM (Caelestia's beat tracker, running only while music plays) divided by it, folded by octaves into ~0.7–1.4×, so slow songs get double-time steps instead of slow motion. Only the tempo is matched, not the beat phase.
- Without Caelestia's beat tracker, the mascots and the Bongo Cat play at normal speed.

### Snow

The far layer is drawn behind the clock and the cut-out subject, the near layer in front of it. The on/off state is stored in `~/.local/state/caelestia/desktop-hud-state.json` (`{"snow": true}`), so it survives restarts and all monitors follow the same toggle. The flake density follows the screen area.

### Layout

- The layout adapts to the screen height (designed at 1920×1080, tested on 1920×1200): weather and To Do stack from the top left, Now Playing is pinned to the bottom left, and the right column (Updates, System, GitLab activity) to the bottom right.
- Widgets keep the same visible distance from Caelestia's frame on every side: from the bar's actual width on the left and from the border elsewhere. The margin (`hud.margin` in `Background.qml`) is 50 px, or more if needed to stay clear of the band along the frame where Caelestia catches drag-to-open gestures on an empty workspace. That band is as wide as the largest `dragThreshold` of the dashboard / launcher / session / sidebar panels in `shell.json`; widgets inside it would not receive clicks. Lower those thresholds to bring the widgets closer to the edges.
- The widgets are drawn on every monitor that has Caelestia's background enabled.

### Language

All widget text is in English, and clock dates use the `en_US` locale (`Qt.locale("en_US")` in `DepthClock.qml`). The `kanji` clock style is intentionally Japanese. Weather condition names come from Caelestia's Weather service. Caelestia's 12-hour clock setting is respected.

---

## Troubleshooting

- **Shell closes together with the terminal**: start it detached, `caelestia shell -r -d`.
- **Widgets near the screen edge don't react to clicks**: they are inside Caelestia's drag-gesture band; see [Layout](#layout).
- **"Quickshell was built against Qt …" warning**: rebuild Quickshell (the Updates widget flags this too).
- **Still running an old Caelestia after a package upgrade**: the seeded copy shadows the package; see [Packaged Caelestia](#packaged-caelestia-caelestia-shell-from-pacmanaur).
- **GitLab widgets stay empty**: check `glab auth status` and `gitlab.host`, then run `python3 ~/.config/quickshell/caelestia/scripts/gitlab_hud.py todos --force` to see the error.

---

## Tested on

| Component | Version |
|-----------|---------|
| **Distro** | CachyOS (Arch-based) |
| **Compositor** | Hyprland |
| **Shell** | Caelestia Shell 2.5.0 (`caelestia-shell` package) |
| **Quickshell** | 0.3.2 |
| **Displays** | 1920×1200 (16:10) + 3840×2160 @1.5 (16:9) |
| **GPU** | AMD Radeon 780M (`amdgpu`) |
| **Qt** | 6.12.x |

---

## Credits

- Original project: **[atheon006/caelestia-desktop-hud](https://github.com/atheon006/caelestia-desktop-hud)**
- Built on top of **[Caelestia Shell](https://github.com/caelestia-dots/shell)** and **[Quickshell](https://quickshell.org)**
- Depth cutout powered by **[rembg](https://github.com/danielgatis/rembg)** ([BiRefNet](https://github.com/ZhengPeng7/BiRefNet) by default)
- Parallax background inpainting by **[LaMa](https://github.com/advimman/lama)** (Apache-2.0, [ONNX export by Carve](https://huggingface.co/Carve/LaMa-ONNX))
- GitLab data through **[glab](https://gitlab.com/gitlab-org/cli)**
- Dancing mascots from **[7TV](https://7tv.app/emotes)**:
  - [ShigurePls](https://7tv.app/emotes/01HBCFJVK0000ECTPKPBM88H60)
  - [konataPls](https://7tv.app/emotes/01FKX0KY6G0004X8QJ9S80KCRD)

## License

[GPL-3.0](LICENSE), like the original project.
