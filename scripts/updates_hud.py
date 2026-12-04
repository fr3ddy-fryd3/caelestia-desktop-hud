#!/usr/bin/env python3
"""
updates_hud.py — pending updates for the desktop HUD (Arch-based systems).

    updates_hud.py [--force]   -> $XDG_CACHE_HOME/caelestia/updates.json

Checks, without root:
  * repo updates with `checkupdates` (pacman-contrib; uses its own sync db, so
    the system's pacman db is never touched),
  * AUR updates with `paru -Qua` or `yay -Qua`,
  * new upstream commits for tracked -git packages (`git ls-remote` of the
    package URL),
  * whether Quickshell was built before the installed Qt (it then warns at
    start and should be rebuilt),
  * whether the running kernel is still the installed one (reboot needed).

Tracked packages: the running kernel's package, caelestia-shell, caelestia-cli
and quickshell / quickshell-git, plus "updates.packages" from
~/.config/caelestia/desktop-hud.json. Every monitor runs its own widget, so a
check is skipped while the cache is fresh and concurrent runs share a lock.
"""
import fcntl
import glob
import json
import os
import re
import shutil
import subprocess
import sys
from datetime import datetime, timezone

HOME = os.path.expanduser("~")
CONFIG_HOME = os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config")
CACHE_HOME = os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache")
CACHE_DIR = os.path.join(CACHE_HOME, "caelestia")
CACHE = os.path.join(CACHE_DIR, "updates.json")
HUD_CONFIG = os.path.join(CONFIG_HOME, "caelestia", "desktop-hud.json")
PACMAN_LOCAL = "/var/lib/pacman/local"

MAX_AGE = 25 * 60
DEFAULT_TRACKED = ["caelestia-shell", "caelestia-cli", "quickshell", "quickshell-git"]
LABELS = {
    "caelestia-shell": "Caelestia Shell",
    "caelestia-cli": "Caelestia CLI",
    "quickshell": "Quickshell",
    "quickshell-git": "Quickshell",
}
UPDATE_LINE = re.compile(r"^(\S+)\s+(\S+)\s+->\s+(\S+)")


def log(msg: str) -> None:
    sys.stderr.write(f"[updates_hud] {msg}\n")


def run(cmd: list[str], timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, timeout=timeout,
                          env={**os.environ, "LC_ALL": "C"})


def parse_updates(text: str) -> dict[str, tuple[str, str]]:
    out = {}
    for line in text.splitlines():
        m = UPDATE_LINE.match(line.strip())
        if m:
            out[m.group(1)] = (m.group(2), m.group(3))
    return out


def local_desc(pkg: str) -> dict[str, str]:
    """Fields of the package's entry in pacman's local db, {} if not installed."""
    for d in glob.glob(os.path.join(PACMAN_LOCAL, f"{pkg}-*")):
        # The directory is <name>-<pkgver>-<pkgrel>; make sure the name matches exactly.
        if os.path.basename(d).rsplit("-", 2)[0] != pkg:
            continue
        fields, key = {}, None
        try:
            with open(os.path.join(d, "desc")) as f:
                for line in f:
                    line = line.rstrip("\n")
                    if line.startswith("%") and line.endswith("%"):
                        key = line.strip("%")
                    elif line and key and key not in fields:
                        fields[key] = line
        except OSError:
            continue
        return fields
    return {}


def kernel_status() -> dict:
    """Running kernel's package, and whether a reboot is needed to use the installed one."""
    running = os.uname().release
    mod_dir = os.path.join("/usr/lib/modules", running)
    pkg = None
    try:
        with open(os.path.join(mod_dir, "pkgbase")) as f:
            pkg = f.read().strip()
    except OSError:
        pass
    reboot = not os.path.isdir(os.path.join(mod_dir, "kernel"))
    if pkg is None:
        # The running kernel's modules were removed by an upgrade: find the package
        # of the same flavour (suffix of the release string, e.g. "zen").
        flavour = running.rsplit("-", 1)[-1]
        for base in glob.glob("/usr/lib/modules/*/pkgbase"):
            try:
                with open(base) as f:
                    name = f.read().strip()
            except OSError:
                continue
            if pkg is None or name.endswith(flavour):
                pkg = name
    return {"package": pkg, "running": running, "reboot": reboot}


def git_commit_behind(pkg: str, version: str) -> bool | None:
    """True if the upstream HEAD differs from the commit in a -git package version."""
    m = re.search(r"g?([0-9a-f]{7,40})(?:-[\d.]+)?$", version)
    url = local_desc(pkg).get("URL", "")
    if not m or not url:
        return None
    try:
        proc = run(["git", "ls-remote", url, "HEAD"], timeout=20)
    except (OSError, subprocess.SubprocessError):
        return None
    head = proc.stdout.split()[0] if proc.returncode == 0 and proc.stdout.strip() else ""
    if not head:
        return None
    return not head.startswith(m.group(1))


def qt_rebuild_needed(pkg: str) -> str | None:
    """Qt version if Qt was upgraded after the package was built, else None."""
    built = local_desc(pkg).get("BUILDDATE")
    if not built:
        return None
    for qt in ("qt6-base", "qt6-declarative"):
        desc = local_desc(qt)
        if desc.get("INSTALLDATE") and int(desc["INSTALLDATE"]) > int(built):
            return desc.get("VERSION", "").split("-")[0] or "?"
    return None


def load_extra_packages() -> list[str]:
    try:
        with open(HUD_CONFIG) as f:
            pkgs = (json.load(f).get("updates") or {}).get("packages") or []
        return [p for p in pkgs if isinstance(p, str)]
    except (OSError, ValueError, AttributeError):
        return []


def check() -> dict:
    errors = []

    repo = {}
    if shutil.which("checkupdates"):
        try:
            proc = run(["checkupdates"], timeout=180)
            # 0: updates, 2: none, anything else: failure (offline, db lock...)
            if proc.returncode in (0, 2):
                repo = parse_updates(proc.stdout)
            else:
                errors.append("checkupdates failed")
        except (OSError, subprocess.SubprocessError):
            errors.append("checkupdates failed")
    else:
        errors.append("checkupdates not found (pacman-contrib)")

    aur = {}
    helper = next((h for h in ("paru", "yay") if shutil.which(h)), None)
    if helper:
        try:
            proc = run([helper, "-Qua"], timeout=120)
            aur = parse_updates(proc.stdout)
            # Exit code 1 with empty output just means "no updates".
            if proc.returncode not in (0, 1):
                errors.append(f"{helper} -Qua failed")
        except (OSError, subprocess.SubprocessError):
            errors.append(f"{helper} -Qua failed")

    kernel = kernel_status()
    tracked = []
    if kernel["package"]:
        tracked.append((kernel["package"], f"Kernel ({kernel['package']})"))
    for pkg in DEFAULT_TRACKED + load_extra_packages():
        if pkg not in [t[0] for t in tracked]:
            tracked.append((pkg, LABELS.get(pkg, pkg)))

    items = []
    for pkg, label in tracked:
        desc = local_desc(pkg)
        if not desc:
            continue
        installed = desc.get("VERSION", "")
        item = {"package": pkg, "label": label, "installed": installed, "available": None, "status": "ok", "note": ""}
        upd = repo.get(pkg) or aur.get(pkg)
        if upd:
            item["available"] = upd[1]
            item["status"] = "update"
        elif pkg.endswith("-git") and git_commit_behind(pkg, installed):
            item["status"] = "update"
            item["note"] = "new commits"
        if pkg.startswith("quickshell"):
            qt = qt_rebuild_needed(pkg)
            if qt and item["status"] == "ok":
                item["status"] = "rebuild"
                item["note"] = f"rebuild for Qt {qt}"
        items.append(item)

    return {
        "fetched_at": datetime.now(timezone.utc).isoformat(),
        "repo_count": len(repo),
        "aur_count": len(aur),
        "aur_helper": helper or "",
        "kernel": kernel,
        "items": items,
        "errors": errors,
    }


def write_cache(payload: dict) -> None:
    os.makedirs(CACHE_DIR, exist_ok=True)
    tmp = f"{CACHE}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2, ensure_ascii=False)
    os.replace(tmp, CACHE)


def main() -> int:
    if not os.path.isdir(PACMAN_LOCAL):
        log("not an Arch-based system (no pacman db), nothing to check")
        return 1
    force = "--force" in sys.argv[1:]
    os.makedirs(CACHE_DIR, exist_ok=True)
    with open(os.path.join(CACHE_DIR, ".updates.json.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            fresh = (datetime.now().timestamp() - os.path.getmtime(CACHE)) < MAX_AGE
        except OSError:
            fresh = False
        if fresh and not force:
            return 0
        payload = check()
        # Offline: keep the previous result instead of claiming "up to date".
        if payload["errors"] and not payload["repo_count"] and os.path.isfile(CACHE) and "checkupdates failed" in payload["errors"]:
            log("check failed, keeping the previous cache: " + "; ".join(payload["errors"]))
            return 0
        write_cache(payload)
    return 0


if __name__ == "__main__":
    sys.exit(main())
