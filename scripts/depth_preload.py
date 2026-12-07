#!/usr/bin/env python3
"""
depth_preload.py — On-demand cutout generator for the Caelestia Depth Clock.

- Watches Caelestia's current wallpaper file ($XDG_STATE_HOME/caelestia/wallpaper/path.txt)
  and generates the cutout + placement analysis as soon as the wallpaper changes.
- Picks up the AI model configured in ~/.config/caelestia/desktop-hud.json
  (isnet-anime, u2net, ...) without a restart.

- When the current wallpaper is done, it prepares the rest of Caelestia's wallpaper
  folder (paths.wallpaperDir) in the background, one wallpaper at a time, newest
  first, so switching wallpapers is instant ("depthClock.pregenerate": false to
  only ever process the current one). The current wallpaper always goes first.
"""
import fcntl
import hashlib
import json
import os
import subprocess
import sys
import time

HOME = os.path.expanduser("~")
STATE_HOME = os.environ.get("XDG_STATE_HOME") or os.path.join(HOME, ".local", "state")
CONFIG_HOME = os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config")
CACHE_HOME = os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache")

WALLPAPER_PATH_FILE = os.path.join(STATE_HOME, "caelestia", "wallpaper", "path.txt")
HUD_CONFIG_FILE = os.path.join(CONFIG_HOME, "caelestia", "desktop-hud.json")
SHELL_CONFIG_FILE = os.path.join(CONFIG_HOME, "caelestia", "shell.json")
WALLPAPER_EXTS = (".png", ".jpg", ".jpeg", ".webp")
RESCAN_INTERVAL = 120
# Older versions of the HUD kept the settings inside Caelestia's shell.json.
LEGACY_CONFIG_FILES = (
    os.path.join(CONFIG_HOME, "caelestia", "shell.json"),
    os.path.join(CONFIG_HOME, "quickshell", "caelestia", "shell.json"),
)
CACHE_DIR = os.path.join(CACHE_HOME, "caelestia", "cutouts")
REMOVE_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "depth_remove.py")
PLATE_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "depth_plate.py")
LOCK_PATH = "/tmp/caelestia-rembg.lock"
DEFAULT_MODEL = "birefnet-general"
POLL_INTERVAL = 1.5

os.environ.setdefault("XDG_DATA_HOME", os.path.join(HOME, ".local", "share"))
if not os.environ.get("U2NET_HOME"):
    os.environ.setdefault("REMBG_HOME", os.path.join(os.environ["XDG_DATA_HOME"], "rembg"))


def log(msg: str) -> None:
    print(f"[depth-preload] {msg}", flush=True)


def get_current_wall() -> str:
    try:
        with open(WALLPAPER_PATH_FILE, "r") as f:
            return f.read().strip()
    except OSError:
        return ""


def read_depth_config(path: str, legacy: bool) -> dict | None:
    try:
        with open(path, "r") as f:
            cfg = json.load(f)
    except (OSError, ValueError):
        return None
    if not isinstance(cfg, dict):
        return None
    if legacy:
        cfg = cfg.get("background")
        if not isinstance(cfg, dict):
            return None
    dc = cfg.get("depthClock")
    return dc if isinstance(dc, dict) else None


def get_depth_config() -> dict:
    dc = read_depth_config(HUD_CONFIG_FILE, legacy=False)
    if dc is not None:
        return dc
    for path in LEGACY_CONFIG_FILES:
        dc = read_depth_config(path, legacy=True)
        if dc is not None:
            return dc
    return {}


def parallax_enabled() -> bool:
    """The plate is needed only when the subject moves apart from the wallpaper."""
    try:
        with open(HUD_CONFIG_FILE, "r") as f:
            par = json.load(f).get("parallax")
    except (OSError, ValueError, AttributeError):
        return True
    if not isinstance(par, dict):
        return True
    layers = par.get("layers")
    subject = not (isinstance(layers, dict) and layers.get("subject") is False)
    return par.get("enabled") is not False and subject


def plate_is_final(plate: str) -> bool:
    """A plate exists and was not made by the fallback fill while LaMa is installed
    (depth_plate.py redoes those)."""
    if not os.path.isfile(plate):
        return False
    try:
        from PIL import Image
        with Image.open(plate) as im:
            method = im.info.get("method", "")
    except Exception:
        return True
    lama = os.path.join(os.environ["XDG_DATA_HOME"], "caelestia-rembg", "models", "lama_fp32.onnx")
    return method not in ("fill", "") or not os.path.isfile(lama)


def ensure_plate(wall_path: str, model: str) -> bool:
    """Background plate for the parallax (see depth_plate.py), made ahead of time.
    False if it had to be made and failed."""
    png, _ = cache_paths(wall_path, model)
    plate = png[:-4] + ".plate.png"
    if not os.path.isfile(png) or not parallax_enabled() or plate_is_final(plate):
        return True
    log(f"Generating parallax plate: {os.path.basename(wall_path)}")
    try:
        # LaMa takes ~1 min of CPU, longer under the service's CPU quota.
        subprocess.run([sys.executable, PLATE_SCRIPT, wall_path, png, plate], timeout=900, check=True)
        return True
    except Exception as e:
        log(f"plate failed: {e}")
        return False


def wallpaper_dir(current: str) -> str:
    """Caelestia's wallpaper folder (paths.wallpaperDir), else the current one's folder."""
    try:
        with open(SHELL_CONFIG_FILE, "r") as f:
            d = (json.load(f).get("paths") or {}).get("wallpaperDir")
        if isinstance(d, str) and d:
            d = os.path.expanduser(d)
            if os.path.isdir(d):
                return d
    except (OSError, ValueError, AttributeError):
        pass
    return os.path.dirname(current) if current else os.path.join(HOME, "Pictures", "Wallpapers")


def list_wallpapers(folder: str) -> list[str]:
    """Images in the folder (recursively, hidden folders skipped), newest first."""
    found = []
    for root, dirs, files in os.walk(folder):
        dirs[:] = [d for d in dirs if not d.startswith(".")]
        for name in files:
            if name.lower().endswith(WALLPAPER_EXTS) and not name.startswith("."):
                path = os.path.join(root, name)
                try:
                    found.append((os.path.getmtime(path), path))
                except OSError:
                    pass
    return [p for _, p in sorted(found, reverse=True)]


def md5_of(path: str, model: str) -> str:
    # Must match DepthClock.qml: Qt.md5(wallpaperPath + "_" + aiModel)
    return hashlib.md5(f"{path}_{model}".encode()).hexdigest()


def cache_paths(path: str, model: str) -> tuple[str, str]:
    h = md5_of(path, model)
    return os.path.join(CACHE_DIR, f"{h}.png"), os.path.join(CACHE_DIR, f"{h}.json")


ANALYSIS_VERSION = 2  # depth_analyse.py VERSION


def is_cached(path: str, model: str) -> bool:
    """Cutout and an up-to-date analysis (an older one is redone, without the model)."""
    png, js = cache_paths(path, model)
    if not (os.path.isfile(png) and os.path.isfile(js)):
        return False
    try:
        with open(js, "r") as f:
            return int(json.load(f).get("version", 1)) >= ANALYSIS_VERSION
    except (OSError, ValueError, AttributeError, TypeError):
        return False


def process_single(wall_path: str, model: str) -> bool:
    if not wall_path or not os.path.isfile(wall_path):
        return False

    cutout_png, cutout_json = cache_paths(wall_path, model)
    if is_cached(wall_path, model):
        return True

    # Same lock as `depth_remove.py --lock` (used by the shell), so the shell and
    # this service never run two models at once.
    with open(LOCK_PATH, "w") as lock_f:
        fcntl.flock(lock_f, fcntl.LOCK_EX)
        if is_cached(wall_path, model):
            return True

        if os.path.isfile(cutout_png):
            log(f"Updating analysis: {os.path.basename(wall_path)}")
        else:
            log(f"Generating cutout ({model}): {os.path.basename(wall_path)}")
        try:
            subprocess.run(
                [sys.executable, REMOVE_SCRIPT, model, wall_path, cutout_png, cutout_json],
                timeout=300,
                check=True,
            )
            log(f"Cutout and analysis ready: {os.path.basename(cutout_png)}")
        except Exception as e:
            log(f"rembg/analysis failed: {e}")
            return False

    return True


def main() -> None:
    try:
        os.nice(15)
    except OSError:
        pass

    os.makedirs(CACHE_DIR, exist_ok=True)

    current_model = get_depth_config().get("model") or DEFAULT_MODEL
    log(f"Service ready (configured model: {current_model}, on-demand mode)")

    last_wall = ""
    backlog: list[str] = []
    last_scan = 0.0
    failed: set[tuple[str, str]] = set()  # (path, model) not retried until a restart

    while True:
        dc = get_depth_config()
        model = dc.get("model") or DEFAULT_MODEL
        if model != current_model:
            log(f"Model changed: {current_model} -> {model}")
            current_model = model
            last_wall = ""
            last_scan = 0.0

        # Nothing to do while the depth effect is switched off.
        if dc.get("enabled", True) is False or dc.get("depthEffect", True) is False:
            last_wall = ""
            time.sleep(POLL_INTERVAL)
            continue

        current = get_current_wall()
        if current and current != last_wall:
            if not is_cached(current, current_model):
                log(f"New wallpaper to process: {os.path.basename(current)}")
                process_single(current, current_model)
            ensure_plate(current, current_model)
            last_wall = current
            continue  # look at the current wallpaper again before anything else

        # Idle: prepare one more wallpaper of the folder, then check the current one again.
        if dc.get("pregenerate", True) is not False:
            now = time.monotonic()
            if not backlog and now - last_scan > RESCAN_INTERVAL:
                last_scan = now
                backlog = [p for p in list_wallpapers(wallpaper_dir(current)) if (p, current_model) not in failed]
            while backlog:
                path = backlog.pop(0)
                if not os.path.isfile(path):
                    continue
                need_cutout = not is_cached(path, current_model)
                png, _ = cache_paths(path, current_model)
                if not need_cutout and (not parallax_enabled() or plate_is_final(png[:-4] + ".plate.png")):
                    continue  # already done: try the next one at once
                if need_cutout:
                    log(f"Preparing in the background: {os.path.basename(path)}")
                ok = process_single(path, current_model) and ensure_plate(path, current_model)
                if not ok:
                    failed.add((path, current_model))
                break
            else:
                time.sleep(POLL_INTERVAL)
            continue

        time.sleep(POLL_INTERVAL)


if __name__ == "__main__":
    main()
