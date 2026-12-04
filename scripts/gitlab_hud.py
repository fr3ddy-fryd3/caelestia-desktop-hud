#!/usr/bin/env python3
"""
gitlab_hud.py — GitLab data for the desktop HUD, fetched with `glab api`.

    gitlab_hud.py todos      -> $XDG_CACHE_HOME/caelestia/gitlab_todos.json
    gitlab_hud.py activity   -> $XDG_CACHE_HOME/caelestia/gitlab_activity.json

The GitLab host comes from "gitlab.host" in ~/.config/caelestia/desktop-hud.json,
otherwise from glab's default host. Authentication is glab's (`glab auth login`).
When a fetch fails the previous cache is kept, so the widgets show stale data
instead of nothing. Every monitor runs its own copy of the widgets, so a fetch
is skipped if the cache is fresh, and concurrent runs are serialized by a lock.
"""
import fcntl
import json
import os
import subprocess
import sys
from collections import Counter
from datetime import date, datetime, timedelta, timezone

HOME = os.path.expanduser("~")
CONFIG_HOME = os.environ.get("XDG_CONFIG_HOME") or os.path.join(HOME, ".config")
CACHE_HOME = os.environ.get("XDG_CACHE_HOME") or os.path.join(HOME, ".cache")
CACHE_DIR = os.path.join(CACHE_HOME, "caelestia")
HUD_CONFIG = os.path.join(CONFIG_HOME, "caelestia", "desktop-hud.json")

# Minimum age (seconds) before a cache is refreshed.
MAX_AGE = {"todos": 90, "activity": 600}

HEATMAP_WEEKS = 16
ACTIVITY_ITEMS = 5
EVENT_PAGES_MAX = 30  # 100 events per page; enough for a very busy year

TODO_ACTIONS = {
    "assigned": "assigned",
    "mentioned": "mentioned",
    "directly_addressed": "mentioned",
    "build_failed": "pipeline failed",
    "marked": "added",
    "approval_required": "approval required",
    "unmergeable": "unmergeable",
    "merge_train_removed": "removed from merge train",
    "member_access_requested": "access request",
    "review_requested": "review requested",
    "review_submitted": "review submitted",
    "okr_checkin_requested": "check-in requested",
    "added_approver": "approver",
    "ssh_key_expired": "SSH key expired",
    "ssh_key_expiring_soon": "SSH key expiring",
}


def log(msg: str) -> None:
    sys.stderr.write(f"[gitlab_hud] {msg}\n")


def load_host() -> str:
    try:
        with open(HUD_CONFIG) as f:
            host = (json.load(f).get("gitlab") or {}).get("host")
        if host:
            return host
    except (OSError, ValueError, AttributeError):
        pass
    try:
        out = subprocess.run(["glab", "config", "get", "host"], capture_output=True, text=True, timeout=10)
        return out.stdout.strip() or "gitlab.com"
    except (OSError, subprocess.SubprocessError):
        return "gitlab.com"


class GitLab:
    def __init__(self, host: str):
        self.host = host

    def _run(self, endpoint: str, include_headers: bool = False) -> str:
        cmd = ["glab", "api", "--hostname", self.host]
        if include_headers:
            cmd.append("--include")
        cmd.append(endpoint)
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=45)
        if proc.returncode != 0:
            raise RuntimeError(f"glab api {endpoint}: {(proc.stderr or proc.stdout).strip()[:300]}")
        return proc.stdout

    def get(self, endpoint: str):
        return json.loads(self._run(endpoint))

    def total(self, endpoint: str) -> int:
        """Item count of a list endpoint, from its X-Total header."""
        sep = "&" if "?" in endpoint else "?"
        raw = self._run(f"{endpoint}{sep}per_page=1", include_headers=True)
        for line in raw.splitlines():
            if line.lower().startswith("x-total:"):
                try:
                    return int(line.split(":", 1)[1].strip())
                except ValueError:
                    break
            if not line.strip():
                break  # end of headers
        return 0


def write_cache(path: str, payload: dict) -> None:
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2, ensure_ascii=False)
    os.replace(tmp, path)


def cache_is_fresh(path: str, max_age: int) -> bool:
    try:
        return (datetime.now().timestamp() - os.path.getmtime(path)) < max_age
    except OSError:
        return False


def now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


# --------------------------------------------------------------------- todos

def fetch_todos(gl: GitLab) -> dict:
    todos = gl.get("todos?state=pending&per_page=50")
    items = []
    for t in todos:
        target = t.get("target") or {}
        project = (t.get("project") or {}).get("path_with_namespace", "")
        ref = (target.get("references") or {}).get("short") or ""
        title = target.get("title") or t.get("body") or ""
        items.append({
            "title": title.strip(),
            "action": TODO_ACTIONS.get(t.get("action_name", ""), t.get("action_name", "").replace("_", " ")),
            "type": t.get("target_type", ""),
            "project": project,
            "ref": ref,
            "url": t.get("target_url", ""),
            "date": t.get("created_at", ""),
        })
    return {"fetched_at": now_iso(), "host": gl.host, "todos": items}


# ------------------------------------------------------------------ activity

def level_for(count: int) -> int:
    # Same buckets as GitLab's own profile calendar.
    if count <= 0:
        return 0
    if count < 10:
        return 1
    if count < 20:
        return 2
    if count < 30:
        return 3
    return 4


def streaks(days: list[tuple[date, int]]) -> tuple[int, int]:
    longest = run = 0
    for _, count in days:
        run = run + 1 if count > 0 else 0
        longest = max(longest, run)
    current = 0
    idx = len(days) - 1
    if idx >= 0 and days[idx][1] == 0:  # today may still be empty
        idx -= 1
    while idx >= 0 and days[idx][1] > 0:
        current += 1
        idx -= 1
    return current, longest


def local_day(iso: str) -> date | None:
    try:
        return datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone().date()
    except ValueError:
        return None


def describe_event(e: dict) -> str:
    action = e.get("action_name", "")
    push = e.get("push_data") or {}
    if push:
        if push.get("commit_title"):
            return push["commit_title"]
        ref = push.get("ref") or ""
        return f"{action} {push.get('ref_type', 'branch')} {ref}".strip()
    target = e.get("target_title") or ""
    kind = {
        "MergeRequest": "MR", "Issue": "issue", "WorkItem": "issue", "Note": "comment",
        "DiffNote": "comment", "DiscussionNote": "comment", "Milestone": "milestone",
    }.get(e.get("target_type") or "", "")
    if e.get("target_type") in ("Note", "DiffNote", "DiscussionNote"):
        noteable = (e.get("note") or {}).get("noteable_type", "")
        kind = {"MergeRequest": "MR", "Issue": "issue"}.get(noteable, "")
        return f"commented on {kind}: {target}".replace(" :", ":") if target else "commented"
    return f"{action} {kind}: {target}".replace("  ", " ") if target else f"{action} {kind}".strip()


def fetch_activity(gl: GitLab) -> dict:
    user = gl.get("user")
    uid = user["id"]

    today = datetime.now().astimezone().date()
    year_ago = today - timedelta(days=365)
    # GitLab's "after" is exclusive and day-based.
    after = (year_ago - timedelta(days=1)).isoformat()

    events = []
    for page in range(1, EVENT_PAGES_MAX + 1):
        chunk = gl.get(f"users/{uid}/events?after={after}&per_page=100&page={page}")
        events.extend(chunk)
        if len(chunk) < 100:
            break

    per_day = Counter()
    kinds = Counter()
    for e in events:
        d = local_day(e.get("created_at", ""))
        if d is None or d < year_ago:
            continue
        per_day[d] += 1
        if e.get("push_data"):
            kinds["pushes"] += 1
        elif e.get("target_type") == "MergeRequest":
            kinds["mrs"] += 1
        elif e.get("target_type") in ("Issue", "WorkItem"):
            kinds["issues"] += 1
        elif e.get("target_type") in ("Note", "DiffNote", "DiscussionNote"):
            kinds["comments"] += 1

    all_days = [(year_ago + timedelta(days=i), 0) for i in range((today - year_ago).days + 1)]
    all_days = [(d, per_day.get(d, 0)) for d, _ in all_days]
    current_streak, longest_streak = streaks(all_days)

    # Heatmap: columns are weeks starting on Sunday, the last one is the current week.
    start = today - timedelta(days=(today.weekday() + 1) % 7) - timedelta(weeks=HEATMAP_WEEKS - 1)
    weeks = []
    for w in range(HEATMAP_WEEKS):
        col = []
        for d in range(7):
            day = start + timedelta(weeks=w, days=d)
            if day > today:
                break
            count = per_day.get(day, 0)
            col.append({"date": day.isoformat(), "count": count, "level": level_for(count)})
        weeks.append(col)

    # Recent activity, with project names resolved (a few lookups at most).
    projects: dict[int, str] = {}
    activity = []
    for e in events:
        if len(activity) >= ACTIVITY_ITEMS:
            break
        pid = e.get("project_id")
        if pid and pid not in projects:
            try:
                projects[pid] = gl.get(f"projects/{pid}").get("path", str(pid))
            except Exception:
                projects[pid] = str(pid)
        activity.append({
            "repo": projects.get(pid, "") if pid else "",
            "title": describe_event(e),
            "date": e.get("created_at", ""),
        })

    def safe_total(endpoint: str) -> int:
        try:
            return gl.total(endpoint)
        except Exception as e:
            log(str(e))
            return 0

    username = user.get("username", "")
    return {
        "fetched_at": now_iso(),
        "host": gl.host,
        "profile": {
            "login": username,
            "name": user.get("name") or username,
            "web_url": user.get("web_url", ""),
        },
        "stats": {
            "total_contributions": sum(per_day.values()),
            "current_streak": current_streak,
            "longest_streak": longest_streak,
            "pushes": kinds["pushes"],
            "mrs": kinds["mrs"],
            "issues": kinds["issues"],
            "comments": kinds["comments"],
        },
        "counts": {
            "projects": safe_total("projects?membership=true&archived=false"),
            "open_mrs": safe_total("merge_requests?scope=created_by_me&state=opened"),
            "reviews": safe_total(f"merge_requests?scope=all&state=opened&reviewer_username={username}"),
            "assigned_issues": safe_total("issues?scope=assigned_to_me&state=opened"),
        },
        "weeks": weeks,
        "activity": activity,
    }


COMMANDS = {
    "todos": (fetch_todos, "gitlab_todos.json"),
    "activity": (fetch_activity, "gitlab_activity.json"),
}


def main() -> int:
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        print(f"Usage: {os.path.basename(sys.argv[0])} {{{'|'.join(COMMANDS)}}} [--force]", file=sys.stderr)
        return 2
    cmd = sys.argv[1]
    force = "--force" in sys.argv[2:]
    fetch, name = COMMANDS[cmd]
    cache = os.path.join(CACHE_DIR, name)

    os.makedirs(CACHE_DIR, exist_ok=True)
    with open(os.path.join(CACHE_DIR, f".{name}.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not force and cache_is_fresh(cache, MAX_AGE[cmd]):
            return 0
        try:
            payload = fetch(GitLab(load_host()))
        except Exception as e:
            log(f"{cmd} fetch failed (keeping cache if available): {e}")
            return 0 if os.path.isfile(cache) else 1
        write_cache(cache, payload)
    return 0


if __name__ == "__main__":
    sys.exit(main())
