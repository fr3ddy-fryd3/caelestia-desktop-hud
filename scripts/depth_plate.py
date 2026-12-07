#!/usr/bin/env python3
"""
depth_plate.py — background "plate" for the parallax effect.

    depth_plate.py <wallpaper> <cutout.png> <plate.png>

The parallax moves the cut-out subject more than the wallpaper. Without help, the
subject would leave a ghost of itself behind: it is still in the wallpaper. The
plate is an RGBA overlay for the wallpaper that paints the subject's area (plus a
small margin for its soft edge) with the background behind it, and is transparent
everywhere else, so the wallpaper keeps its full resolution.

The background is painted by LaMa (large-mask inpainting, Apache-2.0, ~52M
parameters, ONNX, fixed 512x512 input), if its model is installed:
  1. a global pass on the whole image scaled to 512x512 gives the structure
     behind the subject (horizon, ground, walls...);
  2. the band along the outline, the only part the parallax ever uncovers, is
     redone at full resolution in 512x512 tiles. The rest of the hole is given
     to LaMa from the global pass as if it were known, so both join seamlessly.
Without the model (or onnxruntime), a multi-scale fill of the surrounding colours
is used instead (numpy/scipy only). The method is stored in the PNG, and a plate
made by the fallback is redone once LaMa is available.
"""
import fcntl
import os
import sys

import numpy as np
from PIL import Image, PngImagePlugin
from scipy import ndimage

ALPHA_THRESHOLD = 8   # cutout alpha (0-255) counted as "subject"
EDGE_MARGIN = 0.004   # extra margin around the subject, relative to the long side
RING = 0.03           # width of the refined band along the outline, relative to the long side
LAMA_SIZE = 512
TILE_FEATHER = 48     # px over which overlapping tiles blend

DATA_HOME = os.environ.get("XDG_DATA_HOME") or os.path.expanduser("~/.local/share")
LAMA_MODEL = os.path.join(DATA_HOME, "caelestia-rembg", "models", "lama_fp32.onnx")


# ------------------------------------------------------------------ LaMa fill

class Lama:
    def __init__(self, path: str):
        import onnxruntime as ort

        opts = ort.SessionOptions()
        opts.intra_op_num_threads = 2
        opts.inter_op_num_threads = 1
        self.session = ort.InferenceSession(path, opts, providers=["CPUExecutionProvider"])

    def __call__(self, img: np.ndarray, mask: np.ndarray) -> np.ndarray:
        """img: 512x512x3 in [0, 1], mask: 512x512 bool (True = fill) -> 512x512x3 in [0, 1]."""
        out = self.session.run(None, {
            "image": img.transpose(2, 0, 1)[None].astype(np.float32),
            "mask": mask[None, None].astype(np.float32),
        })[0][0].transpose(1, 2, 0)
        return np.clip(out / 255.0, 0, 1)  # this export outputs 0..255


def resize(arr: np.ndarray, size: tuple[int, int], resample=Image.Resampling.BICUBIC) -> np.ndarray:
    """Resize an HxWx3 float image in [0, 1] to (width, height)."""
    im = Image.fromarray((np.clip(arr, 0, 1) * 255).round().astype(np.uint8))
    return np.asarray(im.resize(size, resample), dtype=np.float32) / 255.0


def bias_corrected(out: np.ndarray, reference: np.ndarray, valid: np.ndarray, sigma: float) -> np.ndarray:
    """LaMa drifts in brightness/colour a little: measure its error where the
    true image is known (`valid`), smooth it and carry it into the filled area."""
    wgt = valid.astype(np.float32)
    err = (reference - out) * wgt[..., None]
    num = ndimage.gaussian_filter(err, sigma=(sigma, sigma, 0))
    den = ndimage.gaussian_filter(wgt, sigma=sigma)[..., None]
    return out + np.where(den > 1e-3, num / np.maximum(den, 1e-3), 0)


def add_grain(fill: np.ndarray, img: np.ndarray, hole: np.ndarray, rng: np.random.Generator) -> np.ndarray:
    """LaMa paints smooth areas; wallpapers often have film grain or texture noise.
    Copy the image's own fine detail (high-pass residual) from random known
    patches into the hole so the fill has the same grain."""
    residual = img - ndimage.gaussian_filter(img, sigma=(1.2, 1.2, 0))
    h, w = hole.shape
    patch = 48
    if h <= patch or w <= patch:
        return fill
    # Grain only, no drawing: take patches from flat areas (weak structure at a
    # coarser scale) and clip outliers, so line art never gets copied.
    gray = img.mean(axis=2)
    structure = ndimage.gaussian_gradient_magnitude(gray, sigma=2.5)
    known = ~hole
    flat = structure <= np.percentile(structure[known], 40)
    usable = known & flat
    usable_patch = ndimage.minimum_filter(usable.astype(np.uint8), size=patch) > 0
    candidates = np.argwhere(usable_patch[: h - patch, : w - patch])
    mad = np.median(np.abs(residual[usable])) if usable.any() else 0.0
    limit = max(1e-3, 3.0 * 1.4826 * mad)
    residual = np.clip(residual, -limit, limit)
    if len(candidates) == 0:
        return fill
    noise = np.zeros_like(fill)
    for y in range(0, h, patch):
        for x in range(0, w, patch):
            if not hole[y:y + patch, x:x + patch].any():
                continue
            sy, sx = candidates[rng.integers(len(candidates))]
            ph, pw = min(patch, h - y), min(patch, w - x)
            noise[y:y + ph, x:x + pw] = residual[sy:sy + ph, sx:sx + pw]
    smooth_fill = ndimage.gaussian_filter(fill, sigma=(1.2, 1.2, 0))
    return np.where(hole[..., None], smooth_fill + noise, fill)


def lama_fill(lama: Lama, img: np.ndarray, hole: np.ndarray) -> np.ndarray:
    h, w = hole.shape

    # 1. Global structure
    small = resize(img, (LAMA_SIZE, LAMA_SIZE))
    small_hole = np.asarray(Image.fromarray(hole.astype(np.uint8) * 255).resize((LAMA_SIZE, LAMA_SIZE), Image.Resampling.BILINEAR)) > 0
    small_hole = ndimage.binary_dilation(small_hole, iterations=2)
    global_fill = resize(lama(small, small_hole), (w, h))
    global_fill = bias_corrected(global_fill, img, ~hole, sigma=0.02 * max(w, h))
    context = np.where(hole[..., None], global_fill, img)

    # 2. Full-resolution band along the outline, in tiles
    ring_width = max(24.0, RING * max(w, h))
    ring = hole & (ndimage.distance_transform_edt(hole) <= ring_width)

    # Images smaller than a tile are padded (edge pixels repeated).
    ph, pw = max(h, LAMA_SIZE), max(w, LAMA_SIZE)
    if (ph, pw) != (h, w):
        context_p = np.pad(context, ((0, ph - h), (0, pw - w), (0, 0)), mode="edge")
        ring_p = np.pad(ring, ((0, ph - h), (0, pw - w)))
    else:
        context_p, ring_p = context, ring

    # Blend weight inside a tile: fades out towards the tile's edges, except
    # along the image's own borders.
    ramp = np.minimum(1.0, (np.arange(LAMA_SIZE) + 1) / TILE_FEATHER)

    acc = np.zeros((ph, pw, 3), np.float32)
    wsum = np.zeros((ph, pw), np.float32)
    # A fixed grid of overlapping tiles (at least 2*TILE_FEATHER of overlap), only
    # those with some of the band in them: at most 15 tiles for a 2048x1152 image.
    def starts(length: int) -> list[int]:
        if length <= LAMA_SIZE:
            return [0]
        n = int(np.ceil((length - LAMA_SIZE) / (LAMA_SIZE - 2 * TILE_FEATHER))) + 1
        return sorted({int(round(v)) for v in np.linspace(0, length - LAMA_SIZE, n)})

    for y0 in starts(ph):
        for x0 in starts(pw):
            sl = (slice(y0, y0 + LAMA_SIZE), slice(x0, x0 + LAMA_SIZE))
            if not ring_p[sl].any():
                continue
            out = bias_corrected(lama(context_p[sl], ring_p[sl]), context_p[sl], ~ring_p[sl], sigma=24)

            wy = np.minimum(ramp, ramp[::-1]).copy()
            wx = np.minimum(ramp, ramp[::-1]).copy()
            if y0 == 0: wy[: LAMA_SIZE // 2] = 1
            if y0 + LAMA_SIZE == ph: wy[LAMA_SIZE // 2:] = 1
            if x0 == 0: wx[: LAMA_SIZE // 2] = 1
            if x0 + LAMA_SIZE == pw: wx[LAMA_SIZE // 2:] = 1
            weight = np.outer(wy, wx)
            acc[sl] += out * weight[..., None]
            wsum[sl] += weight

    result = context_p.copy()
    done = ring_p & (wsum > 1e-6)
    result[done] = acc[done] / wsum[done][:, None]
    return add_grain(result[:h, :w], img, hole, np.random.default_rng(0))


# --------------------------------------------------------------- simple fill

def downsample(arr: np.ndarray, factor: int) -> np.ndarray:
    h, w = arr.shape[:2]
    h2, w2 = max(1, h // factor), max(1, w // factor)
    arr = arr[: h2 * factor, : w2 * factor]
    return arr.reshape(h2, factor, w2, factor, *arr.shape[2:]).mean(axis=(1, 3))


def upsample(arr: np.ndarray, shape: tuple[int, int]) -> np.ndarray:
    zoom = (shape[0] / arr.shape[0], shape[1] / arr.shape[1]) + (1,) * (arr.ndim - 2)
    out = ndimage.zoom(arr, zoom, order=1)
    out = out[: shape[0], : shape[1]]
    pad = [(0, shape[0] - out.shape[0]), (0, shape[1] - out.shape[1])] + [(0, 0)] * (arr.ndim - 2)
    return np.pad(out, pad, mode="edge")


def simple_fill(img: np.ndarray, hole: np.ndarray, margin: float) -> np.ndarray:
    """Multi-scale normalized convolution: nearby colours, finest scale first."""
    known = (~hole).astype(np.float32)
    h, w = hole.shape
    result = img.copy()
    remaining = hole.copy()
    num0 = img * known[..., None]
    for level in range(9):
        factor = 2 ** level
        if h // factor < 2 or w // factor < 2:
            break
        num = downsample(num0, factor) if factor > 1 else num0
        den = downsample(known, factor) if factor > 1 else known
        num = upsample(ndimage.gaussian_filter(num, sigma=(1.5, 1.5, 0)), (h, w))
        den = upsample(ndimage.gaussian_filter(den, sigma=1.5), (h, w))
        ok = remaining & (den > 0.125)
        result[ok] = num[ok] / den[ok][:, None]
        remaining &= ~ok
        if not remaining.any():
            break
    if remaining.any():
        result[remaining] = img[~hole].mean(axis=0) if (~hole).any() else 0.5
    depth = ndimage.distance_transform_edt(hole)
    soft = ndimage.gaussian_filter(result, sigma=(3, 3, 0))
    blend = np.clip(depth / (4 * margin), 0, 1)[..., None]
    return result * (1 - blend) + soft * blend


# --------------------------------------------------------------------- plate

def load_lama() -> Lama | None:
    if not os.path.isfile(LAMA_MODEL):
        return None
    try:
        return Lama(LAMA_MODEL)
    except Exception as e:  # onnxruntime missing or the model can't be loaded
        print(f"depth_plate: LaMa unavailable ({e}), using the simple fill", file=sys.stderr)
        return None


def plate_method(path: str) -> str:
    try:
        with Image.open(path) as im:
            return im.info.get("method", "")
    except OSError:
        return ""


def make_plate(wallpaper_path: str, cutout_path: str, plate_path: str, lama: Lama | None) -> None:
    with Image.open(cutout_path) as cut:
        cut = cut.convert("RGBA")
        size = cut.size
        alpha = np.asarray(cut.getchannel("A"))
    with Image.open(wallpaper_path) as wall:
        wall.seek(0)
        img = np.asarray(wall.convert("RGB").resize(size, Image.Resampling.LANCZOS), dtype=np.float32) / 255.0

    subject = alpha > ALPHA_THRESHOLD
    margin = max(3.0, EDGE_MARGIN * max(size))
    hole = ndimage.distance_transform_edt(~subject) <= margin if subject.any() else subject

    if not hole.any():
        result, method = img, "empty"
    elif lama is not None:
        result, method = lama_fill(lama, img, hole), "lama"
    else:
        result, method = simple_fill(img, hole, margin), "fill"

    # Plate alpha: opaque over the hole, feathered by a couple of pixels outside.
    plate_alpha = np.clip(1.0 - (ndimage.distance_transform_edt(~hole) / 2.0), 0, 1) if hole.any() else np.zeros(hole.shape)
    rgba = np.dstack([np.clip(result, 0, 1), plate_alpha]) * 255.0
    out = Image.fromarray(rgba.round().astype(np.uint8), "RGBA")

    info = PngImagePlugin.PngInfo()
    info.add_text("method", method)
    tmp = f"{plate_path}.{os.getpid()}.tmp.png"
    out.save(tmp, format="PNG", compress_level=6, pnginfo=info)
    os.replace(tmp, plate_path)


def main() -> int:
    if len(sys.argv) != 4:
        print("Usage: depth_plate.py <wallpaper> <cutout.png> <plate.png>", file=sys.stderr)
        return 2
    wallpaper, cutout, plate = sys.argv[1:]
    if not os.path.isfile(wallpaper) or not os.path.isfile(cutout):
        print("depth_plate: wallpaper or cutout missing", file=sys.stderr)
        return 1
    plate_dir = os.path.dirname(os.path.abspath(plate))
    os.makedirs(plate_dir, exist_ok=True)
    lama_available = os.path.isfile(LAMA_MODEL)

    def up_to_date() -> bool:
        # Newer than its cutout, and not made by the fallback while LaMa is here.
        return (os.path.isfile(plate) and os.path.getmtime(plate) >= os.path.getmtime(cutout)
                and not (lama_available and plate_method(plate) in ("fill", "")))

    # Fast path, without waiting for anyone: the shell asks for every wallpaper it shows.
    if up_to_date():
        return 0
    # One lock per plate: every monitor asks for the same plate, one makes it and the
    # others wait and reuse it, while plates of other wallpapers (made ahead of time by
    # the preload service) never hold this one up.
    with open(os.path.join(plate_dir, f".{os.path.basename(plate)}.lock"), "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if up_to_date():
            return 0
        try:
            os.nice(10)
        except OSError:
            pass
        make_plate(wallpaper, cutout, plate, load_lama() if lama_available else None)
    return 0


if __name__ == "__main__":
    sys.exit(main())
