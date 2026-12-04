#!/usr/bin/env python3
import glob
import json
import os
import shutil
import subprocess
import time

# Previous sample (for CPU / network deltas). Kept in the per-user runtime dir:
# a fixed name in the shared /tmp collides between users and can be pre-created
# (or symlinked) by someone else.
CACHE = os.path.join(
    os.environ.get("XDG_RUNTIME_DIR") or os.path.expanduser("~/.cache"),
    "caelestia-desktop-hud-sys.json",
)


def read_cpu():
    with open("/proc/stat") as f:
        parts = [int(x) for x in f.readline().split()[1:8]]
    idle = parts[3] + parts[4]
    total = sum(parts)
    return total, idle


def read_net():
    rx = tx = 0
    with open("/proc/net/dev") as f:
        for line in f.readlines()[2:]:
            if ":" not in line:
                continue
            iface, data = line.split(":", 1)
            iface = iface.strip()
            if iface == "lo":
                continue
            cols = data.split()
            rx += int(cols[0])
            tx += int(cols[8])
    return rx, tx


def read_ram():
    info = {}
    with open("/proc/meminfo") as f:
        for line in f:
            k, v = line.split(":", 1)
            info[k] = int(v.strip().split()[0])
    total_kb = info["MemTotal"]
    avail_kb = info.get("MemAvailable", info["MemFree"])
    used_kb = total_kb - avail_kb
    return (used_kb / total_kb) * 100.0, used_kb / 1048576.0, total_kb / 1048576.0


def read_disk():
    st = shutil.disk_usage("/")
    return (st.used / st.total) * 100.0


def read_temp():
    best = None
    for path in glob.glob("/sys/class/thermal/thermal_zone*/temp"):
        try:
            with open(path) as f:
                val = int(f.read().strip()) / 1000.0
            if 10.0 < val < 120.0:
                if best is None or val > best:
                    best = val
        except Exception:
            pass
    if best is None:
        for path in glob.glob("/sys/class/hwmon/hwmon*/temp*_input"):
            try:
                with open(path) as f:
                    val = int(f.read().strip()) / 1000.0
                if 10.0 < val < 120.0:
                    if best is None or val > best:
                        best = val
            except Exception:
                pass
    return best if best is not None else 0.0


def _read(path, default=None):
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return default


def _gpu_cards():
    """DRM cards driven by amdgpu or nvidia, discrete ones first.

    On hybrid laptops the iGPU is the boot VGA device, so a card without
    boot_vga=1 is taken to be the discrete one.
    """
    cards = []
    for card in glob.glob("/sys/class/drm/card[0-9]*"):
        if "-" in os.path.basename(card):  # connectors (card1-eDP-1, ...)
            continue
        dev = os.path.join(card, "device")
        driver = os.path.basename(os.path.realpath(os.path.join(dev, "driver")))
        if driver not in ("amdgpu", "nvidia"):
            continue
        cards.append((_read(os.path.join(dev, "boot_vga")) == "1", driver, dev))
    cards.sort(key=lambda c: c[0])
    return cards


def read_gpu():
    """Load and VRAM of the main GPU, or None when it can't be read.

    A runtime-suspended GPU (a sleeping laptop dGPU) is not touched: reading
    its counters or running nvidia-smi would wake it up and drain the battery.
    """
    cards = _gpu_cards()
    if not cards:
        return None
    _, driver, dev = cards[0]
    if _read(os.path.join(dev, "power", "runtime_status")) == "suspended":
        return {"asleep": True}

    if driver == "amdgpu":
        busy = _read(os.path.join(dev, "gpu_busy_percent"))
        used = _read(os.path.join(dev, "mem_info_vram_used"))
        total = _read(os.path.join(dev, "mem_info_vram_total"))
        if busy is None or used is None or not total:
            return None
        temp = None
        for t in glob.glob(os.path.join(dev, "hwmon", "hwmon*", "temp1_input")):
            val = _read(t)
            if val:
                temp = int(val) / 1000.0
                break
        return {
            "busy": int(busy),
            "vram_used": int(used) / 1024 ** 3,
            "vram_total": int(total) / 1024 ** 3,
            "temp": temp,
        }

    if shutil.which("nvidia-smi"):
        try:
            out = subprocess.run(
                ["nvidia-smi", "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu",
                 "--format=csv,noheader,nounits"],
                capture_output=True, text=True, timeout=3,
            ).stdout.splitlines()[0]
            busy, used, total, temp = (float(x) for x in out.split(","))
            return {"busy": int(busy), "vram_used": used / 1024, "vram_total": total / 1024, "temp": temp}
        except (OSError, subprocess.SubprocessError, ValueError, IndexError):
            return None
    return None


def read_uptime():
    with open("/proc/uptime") as f:
        sec = int(float(f.read().split()[0]))
    h = sec // 3600
    m = (sec % 3600) // 60
    return f"Uptime {h} h {m:02d}"


def fmt_rate(bps):
    mbs = bps / (1024.0 * 1024.0)
    if mbs >= 0.1:
        return f"{mbs:.1f} MB/s"
    kbs = bps / 1024.0
    return f"{kbs:.0f} KB/s"


def main():
    now = time.time()
    c_tot, c_idle = read_cpu()
    rx, tx = read_net()

    prev = {}
    if os.path.isfile(CACHE):
        try:
            with open(CACHE) as f:
                prev = json.load(f)
        except Exception:
            prev = {}

    cpu_pct = 0.0
    rx_rate = 0.0
    tx_rate = 0.0
    if prev:
        dt = max(0.2, now - prev.get("t", now - 2.0))
        dtot = c_tot - prev.get("c_tot", c_tot)
        didle = c_idle - prev.get("c_idle", c_idle)
        if dtot > 0:
            cpu_pct = max(0.0, min(100.0, (1.0 - didle / dtot) * 100.0))
        rx_rate = max(0.0, (rx - prev.get("rx", rx)) / dt)
        tx_rate = max(0.0, (tx - prev.get("tx", tx)) / dt)

    try:
        os.makedirs(os.path.dirname(CACHE), exist_ok=True)
        tmp = f"{CACHE}.{os.getpid()}.tmp"
        with open(tmp, "w") as f:
            json.dump({"t": now, "c_tot": c_tot, "c_idle": c_idle, "rx": rx, "tx": tx}, f)
        os.replace(tmp, CACHE)
    except OSError:
        pass

    ram_pct, ram_used, ram_tot = read_ram()
    disk_pct = read_disk()
    temp = read_temp()
    gpu = read_gpu()
    if gpu and not gpu.get("asleep"):
        gpu = {
            "busy": gpu["busy"],
            "vram_pct": round(gpu["vram_used"] / gpu["vram_total"] * 100.0, 1) if gpu["vram_total"] else 0,
            "vram_text": f"{gpu['vram_used']:.1f} / {gpu['vram_total']:.0f} GB",
            "temp": round(gpu["temp"]) if gpu.get("temp") is not None else None,
        }

    print(json.dumps({
        "cpu": round(cpu_pct),
        "ram_pct": round(ram_pct, 1),
        "ram_text": f"{ram_used:.1f} / {ram_tot:.0f} GB",
        "disk": round(disk_pct),
        "temp": round(temp),
        "down": fmt_rate(rx_rate),
        "up": fmt_rate(tx_rate),
        "uptime": read_uptime(),
        "gpu": gpu,
    }))


if __name__ == "__main__":
    main()
