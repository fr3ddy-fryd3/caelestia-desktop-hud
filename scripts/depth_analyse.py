#!/usr/bin/env python3
"""
depth_analyse.py — Analyse a PNG cutout produced by rembg (and its wallpaper).

    depth_analyse.py <cutout.png> <analysis.json> [wallpaper]

Computes the subject's bounding box and topmost point, and (version 2) a coarse
grid of the image for the shell to place the clock with the clock's real size and
the screen's crop: per cell, how much of it the subject covers, the wallpaper's
mean relative luminance and its luminance spread (texture, detail). Without the
wallpaper the luminance is unknown and the grid holds the subject coverage only.
"""
import sys
import json
import os
from PIL import Image
import numpy as np

VERSION = 2
GRID_W = 128


def srgb_to_linear(c: np.ndarray) -> np.ndarray:
    return np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)


def hexbytes(values: np.ndarray) -> str:
    return np.clip(np.round(values), 0, 255).astype(np.uint8).tobytes().hex()


def make_grid(alpha: np.ndarray, wallpaper_path: str | None) -> dict:
    h, w = alpha.shape
    gw = GRID_W
    gh = max(8, int(round(gw * h / max(1, w))))
    cov = np.asarray(Image.fromarray(((alpha > 80) * 255).astype(np.uint8)).resize((gw, gh), Image.Resampling.BOX), dtype=np.float32)
    grid = {"w": gw, "h": gh, "alpha": hexbytes(cov)}
    if wallpaper_path and os.path.isfile(wallpaper_path):
        with Image.open(wallpaper_path) as wall:
            wall.seek(0)
            rgb = np.asarray(wall.convert("RGB").resize((w, h), Image.Resampling.BILINEAR), dtype=np.float32) / 255.0
        lum = srgb_to_linear(rgb) @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)
        # Perceptual lightness spread: luminance is too compressed in the darks.
        light = np.cbrt(lum)
        def box(arr):
            return np.asarray(Image.fromarray(arr.astype(np.float32), "F").resize((gw, gh), Image.Resampling.BOX), dtype=np.float32)
        mean_lum = box(lum)
        mean_l = box(light)
        spread = np.sqrt(np.maximum(box(light * light) - mean_l * mean_l, 0))
        grid["lum"] = hexbytes(mean_lum * 255)
        grid["spread"] = hexbytes(np.clip(spread * 4, 0, 1) * 255)  # 0.25 lightness std = max
    return grid


def analyze_cutout(image_path: str, output_path: str, wallpaper_path: str | None = None):
    result = {
        "version": VERSION,
        "valid": False,
        "image_width": 0,
        "image_height": 0,
        "top_x": 0.5,
        "top_y": 0.25,
        "bbox": [0.0, 0.0, 1.0, 1.0],
        "subject_width": 0.0,
        "subject_height": 0.0,
    }

    try:
        if not os.path.isfile(image_path):
            raise FileNotFoundError(f"Image not found: {image_path}")

        with Image.open(image_path) as img:
            w, h = img.size
            result["image_width"] = w
            result["image_height"] = h

            if img.mode != "RGBA":
                img = img.convert("RGBA")

            alpha = np.array(img.split()[-1])
            mask = alpha > 80  # threshold that still catches semi-transparent subjects

            count = int(np.count_nonzero(mask))

            if count < 200:
                write_json(output_path, result)
                return

            ys, xs = np.where(mask)
            min_y, max_y = int(ys.min()), int(ys.max())
            min_x, max_x = int(xs.min()), int(xs.max())

            subject_h = max_y - min_y
            subject_w = max_x - min_x

            norm_h = float(subject_h / h)
            norm_w = float(subject_w / w)

            # Horizontal centre of the upper part of the subject (top 30%, i.e. the head)
            top_region_h = max(5, int(subject_h * 0.30))
            top_mask = mask[min_y: min_y + top_region_h, :]
            _, top_xs = np.where(top_mask)

            if len(top_xs) > 0:
                top_x = float(np.mean(top_xs))
            else:
                top_x = float((min_x + max_x) / 2.0)

            norm_top_x = float(top_x / w)
            norm_top_y = float(min_y / h)

            if norm_top_y < 0.05:
                ref_y = min_y + int(subject_h * 0.30)
                norm_top_y = float(ref_y / h)

            norm_bbox = [
                float(min_x / w),
                float(min_y / h),
                float(max_x / w),
                float(max_y / h),
            ]

            result.update({
                "valid": count >= 100,
                "top_x": norm_top_x,
                "top_y": norm_top_y,
                "bbox": norm_bbox,
                "subject_width": norm_w,
                "subject_height": norm_h,
            })

            smart_pos = find_smart_placement(mask, w, h, norm_top_x, norm_top_y, min_y / h)
            if smart_pos is not None:
                result["smart_center_x"], result["smart_center_y"] = smart_pos

            result["grid"] = make_grid(alpha, wallpaper_path)

    except Exception as e:
        sys.stderr.write(f"Error analyzing {image_path}: {e}\n")
        result["valid"] = False

    write_json(output_path, result)


def find_smart_placement(mask: np.ndarray, w: int, h: int, norm_top_x: float, norm_top_y: float, raw_min_y: float):
    """Find an unobstructed yet overlapping clock placement when standard top_y is hidden behind a ceiling/frame."""
    gw = 192
    gh = max(48, int(round(192 * h / max(1, w))))
    grid = np.array(
        Image.fromarray((mask.astype(np.uint8) * 255)).resize((gw, gh), Image.Resampling.BILINEAR)
    ) > 128

    cw = max(12, int(round(gw * 0.22)))
    ch = max(8, int(round(gh * 0.19)))

    # Evaluate occlusion in the standard auto-docked clock box
    std_cx = int(np.clip(norm_top_x * gw - cw / 2.0, 0, gw - cw))
    std_cy = int(np.clip((norm_top_y * gh) - ch * 0.65, 0, gh - ch))
    std_occ = float(grid[std_cy:std_cy + ch, std_cx:std_cx + cw].mean())

    # Standard character/object wallpapers stay on the classic iOS head-docking placement
    if raw_min_y >= 0.05 and std_occ <= 0.55:
        return None

    def search_range(min_occ: float, max_occ: float, max_date_occ: float):
        best = None
        best_score = -1e9
        margin_x = max(2, int(gw * 0.03))
        margin_y = max(2, int(gh * 0.03))
        date_h = max(2, ch // 4)
        for y in range(margin_y, gh - ch - margin_y, 2):
            for x in range(margin_x, gw - cw - margin_x, 2):
                box = grid[y:y + ch, x:x + cw]
                occ = float(box.mean())
                if not (min_occ <= occ <= max_occ):
                    continue
                date_occ = float(box[:date_h, cw // 4: (3 * cw) // 4].mean())
                if date_occ > max_date_occ:
                    continue
                center_dist = abs((x + cw / 2.0) - (gw / 2.0)) / gw
                y_pen = (y / gh) * 0.25
                occ_pen = abs(occ - 0.25) * 1.2
                score = 1.0 - occ_pen - center_dist * 0.6 - y_pen
                if score > best_score:
                    best_score = score
                    best = ((x + cw / 2.0) / gw, (y + ch / 2.0) / gh)
        return best

    return (
        search_range(0.12, 0.42, 0.30)
        or search_range(0.05, 0.50, 0.40)
        or search_range(0.00, 0.45, 0.45)
    )


def write_json(path: str, data: dict):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp_path = f"{path}.{os.getpid()}.tmp"
    with open(tmp_path, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2)
    os.replace(tmp_path, path)


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print("Usage: depth_analyse.py <input_png> <output_json> [wallpaper]")
        sys.exit(1)
    analyze_cutout(sys.argv[1], sys.argv[2], sys.argv[3] if len(sys.argv) > 3 else None)
