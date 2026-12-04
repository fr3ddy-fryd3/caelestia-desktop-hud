#!/usr/bin/env python3
"""
depth_preload.py — On-demand cutout generator for the Caelestia Depth Clock.

- Watches Caelestia's current wallpaper file ($XDG_STATE_HOME/caelestia/wallpaper/path.txt)
  and generates the cutout + placement analysis as soon as the wallpaper changes.
- Picks up the AI model configured in ~/.config/caelestia/desktop-hud.json
  (isnet-anime, u2net, ...) without a restart.

Only the current wallpaper is processed; the wallpaper folder is never scanned.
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
# Older versions of the HUD kept the settings inside Caelestia's shell.json.
LEGACY_CONFIG_FILES = (
    os.path.join(CONFIG_HOME, "caelestia", "shell.json"),
    os.path.join(CONFIG_HOME, "quickshell", "caelestia", "shell.json"),
)
CACHE_DIR = os.path.join(CACHE_HOME, "caelestia", "cutouts")
REMOVE_SCRIPT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "depth_remove.py")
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


def md5_of(path: str, model: str) -> str:
    # Must match DepthClock.qml: Qt.md5(wallpaperPath + "_" + aiModel)
    return hashlib.md5(f"{path}_{model}".encode()).hexdigest()


def cache_paths(path: str, model: str) -> tuple[str, str]:
    h = md5_of(path, model)
    return os.path.join(CACHE_DIR, f"{h}.png"), os.path.join(CACHE_DIR, f"{h}.json")


def is_cached(path: str, model: str) -> bool:
    png, js = cache_paths(path, model)
    return os.path.isfile(png) and os.path.isfile(js)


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

    while True:
        dc = get_depth_config()
        model = dc.get("model") or DEFAULT_MODEL
        if model != current_model:
            log(f"Model changed: {current_model} -> {model}")
            current_model = model
            last_wall = ""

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
            last_wall = current

        time.sleep(POLL_INTERVAL)


if __name__ == "__main__":
    main()
