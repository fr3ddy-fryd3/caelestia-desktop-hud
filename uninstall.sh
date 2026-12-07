#!/usr/bin/env bash
set -Eeuo pipefail

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"

QS_DIR="$CONFIG_HOME/quickshell/caelestia"
CAELESTIA_CFG_DIR="$CONFIG_HOME/caelestia"
HUD_CFG="$CAELESTIA_CFG_DIR/desktop-hud.json"

SYSTEMD_USER_DIR="$CONFIG_HOME/systemd/user"
SERVICE_FILE="$SYSTEMD_USER_DIR/caelestia-depth-preload.service"
SERVICE_WANTS="$SYSTEMD_USER_DIR/default.target.wants/caelestia-depth-preload.service"

BACKUP_RECORD="$STATE_HOME/caelestia-desktop-hud-backup"
SEEDED_MARKER="$QS_DIR/.seeded-from-system"

# Matches qs/quickshell processes running the caelestia config (ERE for pgrep -f).
CAELESTIA_PGREP_PATTERN='(^|/)(qs|quickshell) -c caelestia([[:space:]]|$)'

AUTO_YES=0
REMOVE_SEEDED=0
CHANGED=0
SEEDED_KEPT=0
RESTORE_FAILED=0
BACKUP_DIR=""

usage() {
    cat <<'EOF'
Usage: ./uninstall.sh [OPTIONS]

Remove Caelestia Desktop HUD and restore backed-up files.

Options:
  -y, --yes                Non-interactive mode. The copied (seeded) Caelestia
                           config is KEPT unless --remove-seeded-config is also given.
  --remove-seeded-config   Remove the copied system-wide config without asking.
  -h, --help               Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        -y|--yes)
            AUTO_YES=1
            shift
            ;;
        --remove-seeded-config)
            REMOVE_SEEDED=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1"
            usage
            exit 1
            ;;
    esac
done

info() {
    printf '\033[1;34m==>\033[0m %s\n' "$*"
}

ok() {
    printf '\033[1;32m  ✓\033[0m %s\n' "$*"
}

warn() {
    printf '\033[1;33m  !\033[0m %s\n' "$*"
}

err() {
    printf '\033[1;31m  ✗\033[0m %s\n' "$*" >&2
}

confirm() {
    local prompt="$1"
    local reply=""

    if (( AUTO_YES == 1 )); then
        return 0
    fi

    if [[ ! -t 0 ]]; then
        return 1
    fi

    read -r -p "$prompt [y/N] " reply || reply=""

    [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

# The backup path comes from a file, so treat it as untrusted.
# Valid only if: expected name, a real directory (not a symlink), and its
# parent resolves to the same place as QS_DIR (handles symlinks and "..").
validate_backup_dir() {
    local dir="$1"
    local real_qs real_parent

    [[ -n "$dir" && "$dir" != *$'\n'* ]] || return 1
    [[ "$(basename -- "$dir")" =~ ^\.backup-desktop-hud-[0-9]{8}-[0-9]{6}$ ]] || return 1
    [[ -d "$dir" && ! -L "$dir" ]] || return 1

    real_qs="$(realpath -e -- "$QS_DIR" 2>/dev/null)" || return 1
    real_parent="$(realpath -e -- "$(dirname -- "$dir")" 2>/dev/null)" || return 1

    [[ "$real_parent" == "$real_qs" ]]
}

remove_service() {
    local service_active=0

    if command -v systemctl >/dev/null 2>&1; then
        if systemctl --user is-active --quiet caelestia-depth-preload.service ||
           systemctl --user is-enabled --quiet caelestia-depth-preload.service; then
            service_active=1
        fi
    fi

    if [[ -e "$SERVICE_FILE" || -L "$SERVICE_WANTS" ]] ||
       (( service_active == 1 )); then

        CHANGED=1

        info "Removing depth preload service..."

        if command -v systemctl >/dev/null 2>&1; then
            if ! systemctl --user disable --now \
                caelestia-depth-preload.service >/dev/null 2>&1; then
                warn "Could not completely disable the service."
            fi
        fi

        rm -f -- "$SERVICE_FILE" "$SERVICE_WANTS"

        if command -v systemctl >/dev/null 2>&1; then
            systemctl --user daemon-reload ||
                warn "Systemd daemon reload failed."
        fi

        ok "Service removed"
    fi
}

remove_hud_files() {
    local rc=0
    local f

    for f in \
        DepthClock \
        DesktopAgenda \
        DesktopLyrics \
        DesktopNowPlaying \
        DesktopSectionHeader \
        DesktopSnow \
        DesktopSystem \
        DesktopTodo \
        DesktopUpdates \
        DesktopWeather \
        GithubActivity \
        GitlabActivity
    do
        rm -f -- "$QS_DIR/modules/background/$f.qml" || rc=1
    done

    for f in \
        depth_analyse \
        depth_plate \
        depth_preload \
        depth_remove \
        github_activity \
        gitlab_hud \
        sys_metrics \
        updates_hud
    do
        rm -f -- "$QS_DIR/scripts/$f.py" || rc=1
    done

    rm -f -- \
        "$QS_DIR/assets/shigurepls.webp" \
        "$QS_DIR/assets/konatapls.gif" \
        "$QS_DIR/assets/snowflake.png" || rc=1

    # install.sh records every file it installs. Removing exactly those keeps
    # uninstall correct when the repo gains files between versions. Entries are
    # validated: only plain file names under the three known directories.
    local rel
    if [[ -n "$BACKUP_DIR" && -f "$BACKUP_DIR/manifest.txt" ]]; then
        while IFS= read -r rel || [[ -n "$rel" ]]; do
            [[ "$rel" =~ ^(modules/background/[A-Za-z0-9._-]+\.qml|scripts/[A-Za-z0-9._-]+\.py|assets/[A-Za-z0-9._-]+)$ ]] || continue
            rm -f -- "$QS_DIR/$rel" || rc=1
        done < "$BACKUP_DIR/manifest.txt"
    fi

    return "$rc"
}

# Take the settings install.sh adds back out of a shell.json that did not exist
# before the install, leaving anything else in it alone. Deletes the file if
# nothing else is left. Follows symlinks so dotfile setups keep their link.
strip_hud_json() {
    local target="$1"
    [[ -e "$target" ]] || return 0
    if ! command -v python3 >/dev/null 2>&1; then
        warn "python3 not found; could not remove the HUD settings from $target"
        return 0
    fi
    python3 - "$target" <<'PY' || warn "Could not clean the HUD settings out of $target; please check it by hand."
import json, os, stat, sys

path = os.path.realpath(sys.argv[1])
try:
    with open(path) as f:
        raw = f.read()
    if not raw.strip():
        sys.exit(0)
    data = json.loads(raw)
except (OSError, ValueError) as e:
    sys.exit(f"{path}: {e}")
if not isinstance(data, dict):
    sys.exit(f"{path}: top-level value is not a JSON object")

bg = data.get("background")
if isinstance(bg, dict):
    bg.pop("depthClock", None)
    dc = bg.get("desktopClock")
    if isinstance(dc, dict):
        if dc.get("enabled") is False:
            dc.pop("enabled")
        if not dc:
            bg.pop("desktopClock")
    if bg.get("wallpaperEnabled") is True:
        bg.pop("wallpaperEnabled")
    if not bg:
        data.pop("background")

if not data:
    os.remove(path)
else:
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w") as f:
        json.dump(data, f, indent=4)
        f.write("\n")
    os.chmod(tmp, stat.S_IMODE(os.stat(path).st_mode))
    os.replace(tmp, path)
PY
}

# Put a JSON config back the way it was: restore the saved contents (through
# symlinks, so a dotfile-managed link survives), or, if there was no file
# before the install, remove only what the installer added.
restore_json_config() {
    local name="$1" target="$2" dest
    if [[ -f "$BACKUP_DIR/$name" ]]; then
        dest="$(realpath -m -- "$target")" || return 1
        cp -f -- "$BACKUP_DIR/$name" "$dest"
    elif [[ -e "$BACKUP_DIR/$name.absent" || ! -f "$BACKUP_DIR/manifest.txt" ]]; then
        # No saved copy means there was no file before the install. (Backups
        # made by older installers have no ".absent" marker and no manifest.)
        strip_hud_json "$target"
    fi
}

# desktop-hud.json belongs to the HUD: put back a pre-existing copy if the
# backup has one, otherwise remove it.
restore_hud_config() {
    local dest
    if [[ -f "$BACKUP_DIR/desktop-hud.json" ]]; then
        dest="$(realpath -m -- "$HUD_CFG")" || return 1
        cp -f -- "$BACKUP_DIR/desktop-hud.json" "$dest"
    else
        rm -f -- "$HUD_CFG"
    fi
}

restore_directory() {
    local source="$1"
    local destination="$2"

    if [[ ! -d "$source" || -L "$source" ]]; then
        err "Backup directory is missing or invalid: $source"
        return 1
    fi

    if ! mkdir -p -- "$destination"; then
        err "Could not create destination directory: $destination"
        return 1
    fi

    # Including hidden files as well:-)
    cp -a -- "$source/." "$destination/"
}

restore_backup() {
    if [[ ! -f "$BACKUP_RECORD" ]]; then
        warn "No backup record found at $BACKUP_RECORD."
        return 0
    fi

    # Read and retain the backup path for later cleanup.
    IFS= read -r BACKUP_DIR < "$BACKUP_RECORD" || true

    if [[ -z "$BACKUP_DIR" ]] || ! validate_backup_dir "$BACKUP_DIR"; then
        err "Backup record points to a missing or untrusted directory: ${BACKUP_DIR:-<empty>}"
        err "Nothing was changed. If the backup is really gone, delete $BACKUP_RECORD manually."
        return 1
    fi

    info "Restoring backup from $BACKUP_DIR..."

    if ! remove_hud_files; then
        warn "Could not remove all HUD files."
        RESTORE_FAILED=1
    fi

    if ! restore_directory \
        "$BACKUP_DIR/modules/background" \
        "$QS_DIR/modules/background"; then
        warn "Failed to restore background modules."
        RESTORE_FAILED=1
    fi

    if ! restore_directory \
        "$BACKUP_DIR/scripts" \
        "$QS_DIR/scripts"; then
        warn "Failed to restore scripts."
        RESTORE_FAILED=1
    fi

    if ! restore_json_config caelestia-shell.json "$CAELESTIA_CFG_DIR/shell.json"; then
        warn "Failed to restore Caelestia shell.json."
        RESTORE_FAILED=1
    fi

    if ! restore_json_config qs-shell.json "$QS_DIR/shell.json"; then
        warn "Failed to restore Quickshell shell.json."
        RESTORE_FAILED=1
    fi

    if ! restore_hud_config; then
        warn "Failed to restore $HUD_CFG."
        RESTORE_FAILED=1
    fi

    if (( RESTORE_FAILED == 1 )); then
        err "Restoration incomplete. Backup directory and record have been preserved."
        return 1
    fi

    CHANGED=1
    ok "Original files restored"

    # Do not delete BACKUP_RECORD here: cleanup_backup() needs it.
    return 0
}

remove_seeded_config() {
    local want_remove=0

    [[ -f "$SEEDED_MARKER" ]] || return 0
    [[ -d "$QS_DIR" && ! -L "$QS_DIR" ]] || return 0

    info "A system-wide Caelestia configuration was copied here:"
    info "$QS_DIR"
    info "Removing it discards any changes you made inside that folder."

    if (( REMOVE_SEEDED == 1 )); then
        want_remove=1
    elif (( AUTO_YES == 0 )) &&
         confirm "Remove this user-level copy and use the system-wide configuration again?"; then
        want_remove=1
    fi

    if (( want_remove == 1 )); then
        if rm -rf -- "$QS_DIR"; then
            CHANGED=1
            ok "User-level copy removed"
        else
            err "Could not fully remove $QS_DIR. Backup record preserved."
            return 1
        fi
    else
        SEEDED_KEPT=1
        warn "Kept the user-level copy."
        warn "It will continue to shadow the system-wide Caelestia configuration."
        (( AUTO_YES == 1 )) &&
            warn "Use --remove-seeded-config to remove it non-interactively."
    fi

    return 0
}

cleanup_backup() {
    [[ -n "$BACKUP_DIR" ]] || return 0

    if [[ ! -e "$QS_DIR" ]]; then
        # The seeded copy (and the backup inside it) was removed together.
        :
    elif [[ -e "$BACKUP_DIR" || -L "$BACKUP_DIR" ]]; then
        if ! validate_backup_dir "$BACKUP_DIR"; then
            err "Refusing to clean up an untrusted backup path: $BACKUP_DIR"
            return 1
        fi

        info "Removing backup directory..."

        if ! rm -rf -- "$BACKUP_DIR"; then
            err "Could not remove backup directory."
            return 1
        fi

        ok "Backup directory cleaned up"
    else
        # The user kept the configuration, so a missing backup is unexpected.
        err "Backup directory is missing. Preserving backup record."
        return 1
    fi

    # Remove the record only after successful cleanup.
    if ! rm -f -- "$BACKUP_RECORD"; then
        err "Could not remove backup record $BACKUP_RECORD."
        return 1
    fi
}

get_caelestia_pids() {
    pgrep -u "$UID" -f "$CAELESTIA_PGREP_PATTERN" || true
}

restart_caelestia() {
    local attempt
    local pids
    local pid

    [[ -n "${WAYLAND_DISPLAY:-}" ]] || {
        warn "No Wayland session detected. Restart Caelestia manually."
        return 0
    }

    if ! command -v pgrep >/dev/null 2>&1; then
        warn "pgrep is unavailable. Cannot safely verify shell shutdown."
        return 1
    fi

    if ! command -v caelestia >/dev/null 2>&1; then
        warn "Caelestia command not found."
        return 1
    fi

    info "Stopping existing Caelestia shell..."

    qs -c caelestia kill >/dev/null 2>&1 || true

    for ((attempt = 0; attempt < 25; attempt++)); do
        pids="$(get_caelestia_pids)"

        [[ -z "$pids" ]] && break

        sleep 0.2
    done

    # Fallback: send SIGTERM to remaining Caelestia instances.
    pids="$(get_caelestia_pids)"

    if [[ -n "$pids" ]]; then
        warn "Graceful shutdown did not finish. Sending SIGTERM..."

        while IFS= read -r pid; do
            if [[ -n "$pid" ]]; then
                kill -TERM "$pid" 2>/dev/null || true
            fi
        done <<< "$pids"

        for ((attempt = 0; attempt < 25; attempt++)); do
            pids="$(get_caelestia_pids)"

            [[ -z "$pids" ]] && break

            sleep 0.2
        done
    fi

    pids="$(get_caelestia_pids)"

    if [[ -n "$pids" ]]; then
        warn "Caelestia processes are still running:"
        printf '%s\n' "$pids"
        err "Refusing to launch another instance."
        return 1
    fi

    info "Starting Caelestia shell..."

    setsid caelestia shell -d >/dev/null 2>&1 < /dev/null &

    # Poll for up to ~5 seconds for the new instance to appear.
    for ((attempt = 0; attempt < 25; attempt++)); do
        sleep 0.2
        pids="$(get_caelestia_pids)"
        [[ -n "$pids" ]] && break
    done

    if [[ -n "$pids" ]]; then
        ok "Caelestia restarted"
    else
        warn "Caelestia launch was requested, but no process was detected."
        warn "Check Quickshell logs for errors."
        return 1
    fi
}

main() {
    info "Starting Caelestia Desktop HUD removal..."

    remove_service

    if ! restore_backup; then
        err "Could not restore the backup. Existing backup data has been preserved."
        return 1
    fi

    if (( RESTORE_FAILED == 1 )); then
        err "Uninstallation incomplete. Fix restoration errors before retrying."
        return 1
    fi

    # Handle the seeded copy even when no backup record exists: an install that
    # failed after seeding (but before writing the backup record) leaves only
    # the marker behind, and that copy would otherwise keep shadowing the
    # system-wide config.
    if ! remove_seeded_config; then
        err "Seeded config removal failed. Backup record preserved."
        return 1
    fi

    if [[ -n "$BACKUP_DIR" ]]; then
        if ! cleanup_backup; then
            err "Backup cleanup failed. Backup record preserved."
            return 1
        fi
    fi

    if (( CHANGED == 0 )); then
        ok "No HUD installation changes found."
        if (( SEEDED_KEPT == 1 )); then
            info "Only the copied system-wide config remains (kept at your request)."
        else
            info "Nothing to uninstall. Caelestia was left untouched."
        fi
        return 0
    fi

    if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
        restart_caelestia ||
            warn "Uninstallation completed, but Caelestia needs attention."
    else
        warn "Restart Caelestia manually after entering your Wayland session."
    fi

    echo
    ok "Uninstallation completed!"
}

main "$@"
