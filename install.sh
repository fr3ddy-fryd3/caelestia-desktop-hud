#!/usr/bin/env bash
set -euo pipefail

REPO_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
QS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/quickshell/caelestia"
CAELESTIA_CFG_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/caelestia"
HUD_CFG="$CAELESTIA_CFG_DIR/desktop-hud.json"
VENV_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/caelestia-rembg"
REMBG_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/rembg"
SYSTEMD_USER_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
BACKUP_RECORD="${XDG_STATE_HOME:-$HOME/.local/state}/caelestia-desktop-hud-backup"
# Written when the installer had to copy a system-wide (e.g. pacman) config into
# $QS_DIR, so uninstall.sh knows it may offer to remove that copy again.
SEEDED_MARKER="$QS_DIR/.seeded-from-system"
BACKUP_NAME_RE='^\.backup-desktop-hud-[0-9]{8}-[0-9]{6}$'

INSTALL_DEPTH=1
GITLAB_HOST=""   # from --gitlab-host: always written to the config
GITLAB_DETECTED=""   # first host glab is logged in to: used only if none is configured
AI_MODEL=""   # empty: keep the configured model (default birefnet-general)
AUTO_YES=0   # accepted for compatibility; the installer never prompts

# Temp dir used while copying a system-wide config; removed on any exit.
SEED_TMP=""
cleanup() {
    if [[ -n "$SEED_TMP" && -e "$SEED_TMP" ]]; then
        chmod -R u+w -- "$SEED_TMP" 2>/dev/null || true
        rm -rf -- "$SEED_TMP"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

usage() {
    cat <<'EOF'
Usage: ./install.sh [OPTIONS]

Install Caelestia Desktop HUD (depth-effect clock + Material You desktop widgets).

Options:
  --no-depth         Skip Python rembg venv, AI model download, and depth service
  --model <name>     AI segmentation model to use and pre-download
                     (default: the configured one, else birefnet-general)
                     Alternatives: u2net (smaller/faster), isnet-anime, silueta
  --gitlab-host <h>  GitLab instance for the To-Do and activity widgets
                     (default: the configured one, else the first host that
                     `glab auth status` shows as logged in)
  -y, --yes          Non-interactive mode (assume yes to prompts)
  -h, --help         Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-depth) INSTALL_DEPTH=0; shift ;;
        --model) AI_MODEL="${2:?Missing model name}"; shift 2 ;;
        --gitlab-host) GITLAB_HOST="${2:?Missing host name}"; shift 2 ;;
        -y|--yes) AUTO_YES=1; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "Unknown option: $1"; usage; exit 1 ;;
    esac
done

info()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
ok()    { printf '\033[1;32m  ✓\033[0m %s\n' "$*"; }
warn()  { printf '\033[1;33m  !\033[0m %s\n' "$*"; }
err()   { printf '\033[1;31m  ✗\033[0m %s\n' "$*" >&2; }

# Write the HUD settings and adjust Caelestia's shell.json.
#   merge_config <shell.json> <desktop-hud.json> <model> <depth 0|1> [write|check]
# shell.json: the built-in desktop clock is disabled and any "background.depthClock"
# block left by older HUD versions is moved out (Caelestia >= 2.5 validates
# shell.json and warns about unknown options). desktop-hud.json: the depthClock
# settings; existing values are kept, except depthEffect (follows --no-depth)
# and model (follows --model when given). "check" validates both files without writing anything.
# "write" edits atomically and keeps each file's mode. Symlinks (e.g. dotfile
# managers) are followed, so the link itself is preserved.
merge_config() {
    local shell_json="$1" hud_json="$2" model="$3" depth_enabled="$4" mode="${5:-write}"
    if [[ "$mode" == write ]]; then
        mkdir -p "$(dirname "$(realpath -m -- "$shell_json")")" "$(dirname "$(realpath -m -- "$hud_json")")"
    fi
    python3 - "$shell_json" "$hud_json" "$model" "$depth_enabled" "$mode" "$GITLAB_HOST" "$GITLAB_DETECTED" <<'PY'
import json, os, stat, sys

shell_path = os.path.realpath(sys.argv[1])
hud_path = os.path.realpath(sys.argv[2])
model, depth_flag, mode = sys.argv[3], (sys.argv[4] == "1"), sys.argv[5]
gitlab_host, gitlab_detected = sys.argv[6], sys.argv[7]

def fail(path, msg):
    sys.exit(f"{path}: {msg}")

def load(path):
    if not os.path.isfile(path):
        return {}
    try:
        with open(path, "r") as f:
            raw = f.read()
    except OSError as e:
        fail(path, f"cannot read file: {e}")
    if not raw.strip():
        return {}
    try:
        data = json.loads(raw)
    except ValueError as e:
        fail(path, f"not valid JSON ({e})")
    if not isinstance(data, dict):
        fail(path, "top-level value is not a JSON object")
    return data

def sub(path, parent, key):
    value = parent.setdefault(key, {})
    if not isinstance(value, dict):
        fail(path, f"'{key}' is not a JSON object")
    return value

def save(path, data):
    tmp = f"{path}.tmp.{os.getpid()}"
    try:
        with open(tmp, "w") as f:
            json.dump(data, f, indent=4)
            f.write("\n")
        if os.path.exists(path):
            os.chmod(tmp, stat.S_IMODE(os.stat(path).st_mode))
        os.replace(tmp, path)
    except BaseException:
        if os.path.exists(tmp):
            os.remove(tmp)
        raise

shell = load(shell_path)
hud = load(hud_path)

bg = sub(shell_path, shell, "background")
bg.setdefault("wallpaperEnabled", True)
sub(shell_path, bg, "desktopClock")["enabled"] = False
legacy = bg.pop("depthClock", None)
if not isinstance(legacy, dict):
    legacy = {}

dc = sub(hud_path, hud, "depthClock")
for key, default in (("enabled", True), ("mode", "auto"), ("style", "ios"), ("size", "mini")):
    dc.setdefault(key, legacy.get(key, default))
dc["depthEffect"] = depth_flag
if model:
    dc["model"] = model
else:
    dc.setdefault("model", legacy.get("model", "birefnet-general"))
dc.setdefault("pregenerate", True)

gl = sub(hud_path, hud, "gitlab")
if gitlab_host:
    gl["host"] = gitlab_host
elif gitlab_detected:
    gl.setdefault("host", gitlab_detected)

wg = sub(hud_path, hud, "widgets")
for key in ("system", "updates"):
    wg.setdefault(key, True)

px = sub(hud_path, hud, "parallax")
for key, default in (("enabled", True), ("cursor", True), ("workspaces", True), ("strength", 1.0)):
    px.setdefault(key, default)
layers = sub(hud_path, px, "layers")
for key, default in (("wallpaper", True), ("subject", True), ("clock", False), ("snow", True)):
    layers.setdefault(key, default)

if mode == "check":
    sys.exit(0)

save(shell_path, shell)
save(hud_path, hud)
PY
}

# Refuse to continue if the config files cannot be merged safely.
preflight_config() {
    if ! merge_config "$CAELESTIA_CFG_DIR/shell.json" "$HUD_CFG" "$AI_MODEL" "$INSTALL_DEPTH" check; then
        err "Refusing to modify the configuration (see the message above)."
        err "Fix or move that file, then re-run the installer. Nothing has been changed."
        return 1
    fi
}

# Look for a system-wide Caelestia Quickshell config (e.g. the pacman package
# installs to /etc/xdg/quickshell/caelestia). Prints the path, or returns 1.
find_system_qs_dir() {
    local -a dirs
    local d
    IFS=: read -ra dirs <<< "${XDG_CONFIG_DIRS:-/etc/xdg}"
    for d in "${dirs[@]}"; do
        [[ -n "$d" && -d "$d/quickshell/caelestia" ]] || continue
        printf '%s\n' "$d/quickshell/caelestia"
        return 0
    done
    return 1
}

# Copy a (possibly root-owned) config into the user's config dir as a real,
# writable directory. Quickshell prefers $XDG_CONFIG_HOME over XDG_CONFIG_DIRS,
# so this copy takes precedence over the packaged one.
#
# The copy is built in a temp dir (with the marker already inside) and moved
# into place in one step, so an interrupted copy can never leave a half-seeded
# $QS_DIR behind that later runs would mistake for a real user config.
seed_user_config() {
    local src="$1" parent
    parent="$(dirname "$QS_DIR")"
    mkdir -p "$parent"
    SEED_TMP="$parent/.caelestia-seed.$$"
    rm -rf -- "$SEED_TMP"
    mkdir -- "$SEED_TMP"
    cp -rL -- "$src/." "$SEED_TMP/"
    chmod -R u+rwX -- "$SEED_TMP"
    printf '%s\n' "$src" > "$SEED_TMP/.seeded-from-system"
    if [[ -L "$QS_DIR" ]]; then
        rm -f -- "$QS_DIR"
    fi
    mv -T -- "$SEED_TMP" "$QS_DIR"
    SEED_TMP=""
    ok "Copied $src -> $QS_DIR"
}

# Print the existing backup dir if a previous install left a valid one. On a
# re-install the files in $QS_DIR are already the HUD's, so backing them up
# again would overwrite the pristine backup and break uninstall.
find_reusable_backup() {
    local prev="" real_qs real_parent
    [[ -f "$BACKUP_RECORD" ]] || return 1
    IFS= read -r prev < "$BACKUP_RECORD" || true
    [[ -n "$prev" && "$(basename -- "$prev")" =~ $BACKUP_NAME_RE ]] || return 1
    [[ -d "$prev" && ! -L "$prev" ]] || return 1
    real_qs="$(realpath -e -- "$QS_DIR" 2>/dev/null)" || return 1
    real_parent="$(realpath -e -- "$(dirname -- "$prev")" 2>/dev/null)" || return 1
    [[ "$real_parent" == "$real_qs" ]] || return 1
    printf '%s\n' "$prev"
}

# Keep a copy of a JSON config (contents, following symlinks), or remember that
# it did not exist so uninstall can remove what we add.
backup_json() {
    local src="$1" name="$2"
    if [[ -e "$src" ]]; then
        cp -L --preserve=mode,timestamps -- "$src" "$BACKUP_DIR/$name"
    else
        : > "$BACKUP_DIR/$name.absent"
    fi
}

info "Checking dependencies..."
missing_req=()
for cmd in python3 qs; do
    command -v "$cmd" >/dev/null 2>&1 || missing_req+=("$cmd")
done
if (( ${#missing_req[@]} > 0 )); then
    err "Missing required commands: ${missing_req[*]}"
    exit 1
fi

# GitLab widgets (To-Do list + activity) go through glab and its login.
if command -v glab >/dev/null 2>&1; then
    # glab exits non-zero if *any* configured host is not logged in; only the output matters.
    GITLAB_DETECTED="$( (glab auth status 2>&1 || true) | sed -n 's/.*Logged in to \([^ ]*\) as .*/\1/p' | head -n1)"
    if [[ -z "$GITLAB_HOST$GITLAB_DETECTED" ]]; then
        warn "glab is not logged in to any GitLab host — run 'glab auth login' for the To-Do and GitLab widgets."
    fi
else
    warn "'glab' (GitLab CLI) not found — the To-Do and GitLab widgets need it ('glab auth login')."
fi

# Updates widget: checkupdates (pacman-contrib) for repo packages, paru/yay for AUR.
if [[ -d /var/lib/pacman/local ]] && ! command -v checkupdates >/dev/null 2>&1; then
    warn "'checkupdates' not found — install pacman-contrib for the Updates widget."
fi
if command -v fc-list >/dev/null 2>&1; then
    fc-list : family | grep -qi "Rubik" || warn "Font 'Rubik' not found — install ttf-rubik (or google-fonts) for exact typography."
fi

preflight_config || exit 1

# A symlink into a root-owned location (e.g. ~/.config/quickshell/caelestia ->
# /etc/xdg/quickshell/caelestia) passes the checks below, but every write after
# that would hit a read-only directory. Replace it with a real copy.
if [[ -L "$QS_DIR" ]]; then
    link_target="$(readlink -f -- "$QS_DIR" || true)"
    if [[ -n "$link_target" && -d "$link_target" && ! -w "$link_target" ]]; then
        warn "$QS_DIR is a symlink to read-only $link_target"
        warn "Replacing the symlink with a writable copy."
        seed_user_config "$link_target"
    fi
fi

if [[ ! -d "$QS_DIR" ]]; then
    if sys_dir="$(find_system_qs_dir)"; then
        warn "No user-level config at $QS_DIR; found system-wide Caelestia at $sys_dir"
        warn "Copying it so it can be modified without root."
        warn "The copy takes precedence over the package, so caelestia-shell updates won't apply until it is removed (./uninstall.sh offers to do this)."
        seed_user_config "$sys_dir"
    else
        err "Caelestia Quickshell config not found at: $QS_DIR"
        err "(also searched XDG_CONFIG_DIRS: ${XDG_CONFIG_DIRS:-/etc/xdg})"
        echo "Please install Caelestia shell first: https://github.com/caelestia-dots/shell"
        exit 1
    fi
fi

if [[ ! -w "$QS_DIR" ]]; then
    err "$QS_DIR is not writable by the current user."
    exit 1
fi

# A copy of the packaged config does not follow caelestia-shell updates. If the
# package changed since the copy was made, the shell keeps running the old
# version (with the HUD on top), which is how things break after an upgrade.
if [[ -f "$SEEDED_MARKER" ]]; then
    seeded_src=""
    IFS= read -r seeded_src < "$SEEDED_MARKER" || true
    if [[ -n "$seeded_src" && -d "$seeded_src" ]]; then
        diff_excludes=(--exclude='.backup-desktop-hud-*' --exclude='.seeded-from-system'
                       --exclude='.qmlls.ini' --exclude='shell.json' --exclude='__pycache__'
                       --exclude='shigurepls.webp' --exclude='konatapls.gif' --exclude='snowflake.png')
        for f in "$REPO_DIR"/modules/background/*.qml "$REPO_DIR"/scripts/*.py; do
            diff_excludes+=(--exclude="$(basename "$f")")
        done
        # Files that exist only in the copy (the HUD's scripts/, user additions)
        # are fine; changed files or files only in the package are not.
        diff_out="$(diff -rq "${diff_excludes[@]}" -- "$seeded_src" "$QS_DIR" 2>/dev/null || true)"
        if [[ -n "$diff_out" ]] && grep -qvF "Only in $QS_DIR" <<< "$diff_out"; then
            warn "$QS_DIR is a copy of $seeded_src but no longer matches it"
            warn "(caelestia-shell was probably upgraded, or the copy was edited)."
            warn "The shell runs the copy, not the package. To refresh it from the package:"
            warn "  ./uninstall.sh --remove-seeded-config && ./install.sh"
        fi
    fi
fi

mkdir -p "$(dirname "$BACKUP_RECORD")"

if BACKUP_DIR="$(find_reusable_backup)"; then
    info "Keeping the existing backup of your original files: $BACKUP_DIR"
    # A backup made by an older installer has no manifest and no ".absent"
    # markers; a missing saved shell.json there means it did not exist.
    if [[ ! -f "$BACKUP_DIR/manifest.txt" ]]; then
        for name in caelestia-shell.json qs-shell.json; do
            if [[ ! -f "$BACKUP_DIR/$name" ]]; then : > "$BACKUP_DIR/$name.absent"; fi
        done
    fi
else
    TS="$(date +%Y%m%d-%H%M%S)"
    BACKUP_DIR="$QS_DIR/.backup-desktop-hud-$TS"
    info "Backing up existing files to $BACKUP_DIR..."
    mkdir -p "$BACKUP_DIR/modules/background" "$BACKUP_DIR/scripts"

    for f in "$REPO_DIR"/modules/background/*.qml; do
        base="$(basename "$f")"
        if [[ -f "$QS_DIR/modules/background/$base" ]]; then
            cp -a "$QS_DIR/modules/background/$base" "$BACKUP_DIR/modules/background/$base"
        fi
    done
    for f in "$REPO_DIR"/scripts/*.py; do
        base="$(basename "$f")"
        if [[ -f "$QS_DIR/scripts/$base" ]]; then
            cp -a "$QS_DIR/scripts/$base" "$BACKUP_DIR/scripts/$base"
        fi
    done
    backup_json "$CAELESTIA_CFG_DIR/shell.json" caelestia-shell.json
    backup_json "$HUD_CFG" desktop-hud.json
fi

# List everything this version installs, so uninstall removes exactly that 
# (and keeps working if the repo gains or drops files between versions).
MANIFEST="$BACKUP_DIR/manifest.txt"
{
    if [[ -f "$MANIFEST" ]]; then cat "$MANIFEST"; fi
    for f in "$REPO_DIR"/modules/background/*.qml; do printf 'modules/background/%s\n' "$(basename "$f")"; done
    for f in "$REPO_DIR"/scripts/*.py; do printf 'scripts/%s\n' "$(basename "$f")"; done
    printf 'assets/shigurepls.webp\nassets/konatapls.gif\nassets/snowflake.png\n'
} | sort -u > "$MANIFEST.new"
mv -f -- "$MANIFEST.new" "$MANIFEST"

echo "$BACKUP_DIR" > "$BACKUP_RECORD"
ok "Backup saved"

info "Installing QML modules, Python scripts, and mascot assets..."
mkdir -p "$QS_DIR/modules/background" "$QS_DIR/scripts" "$QS_DIR/assets"
cp -f "$REPO_DIR"/modules/background/*.qml "$QS_DIR/modules/background/"
cp -f "$REPO_DIR"/scripts/*.py "$QS_DIR/scripts/"
chmod +x "$QS_DIR"/scripts/*.py
cp -f "$REPO_DIR"/assets/shigurepls.webp "$REPO_DIR"/assets/konatapls.gif "$REPO_DIR"/assets/snowflake.png "$QS_DIR/assets/"
ok "Overlay files installed into $QS_DIR"

# Widgets that older versions installed and this one no longer ships.
for rel in modules/background/GithubActivity.qml modules/background/DesktopAgenda.qml scripts/github_activity.py; do
    if [[ -f "$QS_DIR/$rel" && ! -f "$REPO_DIR/$rel" ]]; then
        rm -f -- "$QS_DIR/$rel"
        ok "Removed obsolete $rel"
    fi
done

info "Updating Caelestia configuration..."
merge_config "$CAELESTIA_CFG_DIR/shell.json" "$HUD_CFG" "$AI_MODEL" "$INSTALL_DEPTH"
ok "Disabled the built-in desktop clock in shell.json"
ok "Depth clock settings written to $HUD_CFG"
AI_MODEL="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["depthClock"]["model"])' "$HUD_CFG")"
GITLAB_HOST="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("gitlab", {}).get("host", ""))' "$HUD_CFG")"
UPDATES_ENABLED="$(python3 -c 'import json, sys; print("no" if json.load(open(sys.argv[1])).get("widgets", {}).get("updates") is False else "yes")' "$HUD_CFG")"

if (( INSTALL_DEPTH == 1 )); then
    info "Setting up isolated Python environment for Depth Clock ($VENV_DIR)..."
    if [[ ! -x "$VENV_DIR/bin/python3" ]]; then
        python3 -m venv "$VENV_DIR"
    fi
    "$VENV_DIR/bin/pip" install --upgrade pip >/dev/null
    "$VENV_DIR/bin/pip" install "rembg[cpu]" onnxruntime pillow numpy scipy
    ok "Python rembg environment ready"

    info "Pre-downloading AI segmentation model '$AI_MODEL' (first time may take a few minutes)..."
    mkdir -p "$REMBG_HOME"
    REMBG_HOME="$REMBG_HOME" "$VENV_DIR/bin/python3" -c "import sys; from rembg import new_session; new_session(sys.argv[1])" "$AI_MODEL"
    ok "Model '$AI_MODEL' ready in $REMBG_HOME"

    # LaMa inpainting model (~208 MB, Apache-2.0) for the parallax background plate.
    # Without it depth_plate.py falls back to a simpler fill.
    LAMA_MODEL="$VENV_DIR/models/lama_fp32.onnx"
    if [[ ! -f "$LAMA_MODEL" ]]; then
        info "Downloading the LaMa inpainting model for the parallax background..."
        mkdir -p "$VENV_DIR/models"
        if "$VENV_DIR/bin/python3" - "$LAMA_MODEL" <<'PYLAMA'
import os, sys, urllib.request
dest = sys.argv[1]
tmp = dest + ".part"
urllib.request.urlretrieve("https://huggingface.co/Carve/LaMa-ONNX/resolve/main/lama_fp32.onnx", tmp)
if os.path.getsize(tmp) < 100_000_000:
    os.remove(tmp)
    sys.exit("download incomplete")
os.replace(tmp, dest)
PYLAMA
        then
            ok "LaMa model ready in $LAMA_MODEL"
        else
            warn "LaMa download failed: the parallax plate uses a simpler fill (re-run the installer to retry)."
        fi
    fi

    info "Installing systemd user service for on-demand wallpaper cutout generation..."
    mkdir -p "$SYSTEMD_USER_DIR"
    cp -f "$REPO_DIR/systemd/caelestia-depth-preload.service" "$SYSTEMD_USER_DIR/caelestia-depth-preload.service"
    if command -v systemctl >/dev/null 2>&1; then
        if systemctl --user daemon-reload && systemctl --user enable --now caelestia-depth-preload.service; then
            ok "Service caelestia-depth-preload.service enabled & started"
        else
            warn "Could not enable the systemd user service (no user session running?)."
            warn "Enable it later with: systemctl --user enable --now caelestia-depth-preload.service"
        fi
    else
        warn "systemctl not found — start $QS_DIR/scripts/depth_preload.py manually."
    fi
else
    warn "Skipping depth cutout venv & service (--no-depth)."
fi

mkdir -p "${XDG_CACHE_HOME:-$HOME/.cache}/caelestia"
if command -v glab >/dev/null 2>&1 && [[ -n "$GITLAB_HOST" ]]; then
    info "Fetching GitLab To-Do list and activity from $GITLAB_HOST..."
    python3 "$QS_DIR/scripts/gitlab_hud.py" todos --force || warn "GitLab To-Do fetch failed (will retry on schedule)"
    python3 "$QS_DIR/scripts/gitlab_hud.py" activity --force || warn "GitLab activity fetch failed (will retry on schedule)"
fi

if [[ -d /var/lib/pacman/local && "$UPDATES_ENABLED" == "yes" ]]; then
    info "Checking for package updates..."
    python3 "$QS_DIR/scripts/updates_hud.py" --force || warn "Update check failed (will retry on schedule)"
fi

if [[ -z "${WAYLAND_DISPLAY:-}" ]]; then
    warn "No WAYLAND_DISPLAY detected in this shell — restart Caelestia manually with: caelestia shell -d"
elif ! command -v caelestia >/dev/null 2>&1; then
    warn "'caelestia' command not found — restart the shell manually once it is available."
else
    info "Restarting Caelestia shell..."
    # Stop every running Caelestia instance by PID. `qs -c caelestia kill` is not
    # enough: it resolves the config path *now*, so after a packaged config was
    # copied to $QS_DIR it targets the copy and misses the instance still
    # running from /etc/xdg, leaving two shells on screen.
    caelestia_pids() {
        qs list --all 2>/dev/null | awk '
            /Process ID:/  { pid = $3 }
            /Config path:/ { if ($3 ~ /\/quickshell\/caelestia\/shell\.qml$/) print pid }'
    }
    for pid in $(caelestia_pids); do
        qs kill --pid "$pid" >/dev/null 2>&1 || kill -TERM "$pid" 2>/dev/null || true
    done
    for _ in {1..25}; do
        [[ -z "$(caelestia_pids)" ]] && break
        sleep 0.2
    done
    if [[ -n "$(caelestia_pids)" ]]; then
        warn "Caelestia is still running (PIDs: $(caelestia_pids | tr '\n' ' '))."
        warn "Not starting a second instance; restart it manually with: caelestia shell -d"
    else
        setsid caelestia shell -d >/dev/null 2>&1 < /dev/null &
        ok "Caelestia restarted"
    fi
fi

echo
ok "Installation complete!"
echo "   • GitLab    : ${GITLAB_HOST:-not configured} (To-Do list + activity, via glab)"
echo "   • Clock cfg : ~/.config/caelestia/desktop-hud.json (style, size, model)"
echo "   • Restore   : ./uninstall.sh"
