#!/usr/bin/env python3
"""Generate a cutout and its placement analysis in a serialized worker process."""
import fcntl
import json
import os
import subprocess
import sys

from PIL import Image

MAX_IMAGE_SIDE = 2048
LOCK_PATH = "/tmp/caelestia-rembg.lock"


def process_image(model: str, input_path: str, output_path: str) -> None:
    os.environ.setdefault("REMBG_HOME", os.path.expanduser("~/.local/share/rembg"))
    import onnxruntime as ort
    from rembg import new_session, remove

    os.nice(10)
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    options.inter_op_num_threads = 1
    options.enable_cpu_mem_arena = False
    options.enable_mem_pattern = False

    # rembg's keyword is `sess_opts`; anything else is silently swallowed by
    # **kwargs and the thread limits above would never apply.
    session = new_session(model, sess_opts=options)
    temporary_path = output_path + ".tmp.png"
    try:
        with Image.open(input_path) as image:
            image.seek(0)
            image.thumbnail(
                (MAX_IMAGE_SIDE, MAX_IMAGE_SIDE),
                Image.Resampling.LANCZOS,
            )
            cutout = remove(image, session=session)
            cutout.save(temporary_path, format="PNG")
        os.replace(temporary_path, output_path)
    finally:
        if os.path.exists(temporary_path):
            os.remove(temporary_path)


ANALYSIS_VERSION = 2  # depth_analyse.py VERSION


def analysis_outdated(path: str) -> bool:
    """Missing, or made by an older depth_analyse.py (redone: it takes a second)."""
    try:
        with open(path, "r") as f:
            return int(json.load(f).get("version", 1)) < ANALYSIS_VERSION
    except (OSError, ValueError, AttributeError, TypeError):
        return True


def process_wallpaper(model: str, input_path: str, output_path: str, analysis_path: str) -> None:
    if not os.path.isfile(output_path):
        subprocess.run(
            [sys.executable, os.path.abspath(__file__), "--worker", model, input_path, output_path],
            timeout=300,
            check=True,
        )

    if analysis_outdated(analysis_path):
        analysis_script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "depth_analyse.py")
        subprocess.run(
            [sys.executable, analysis_script, output_path, analysis_path, input_path],
            timeout=60,
            check=True,
        )


def main() -> None:
    if len(sys.argv) > 1 and sys.argv[1] == "--worker":
        if len(sys.argv) != 5:
            print("Usage: depth_remove.py --worker <model> <input_image> <output_png>", file=sys.stderr)
            sys.exit(1)
        process_image(sys.argv[2], sys.argv[3], sys.argv[4])
        return

    lock_requested = "--lock" in sys.argv
    args = [arg for arg in sys.argv[1:] if arg != "--lock"]
    if len(args) != 4:
        print(
            "Usage: depth_remove.py [--lock] <model> <input_image> <output_png> <analysis_json>",
            file=sys.stderr,
        )
        sys.exit(1)

    model, input_path, output_path, analysis_path = args
    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
    if lock_requested:
        with open(LOCK_PATH, "w") as lock_file:
            fcntl.flock(lock_file, fcntl.LOCK_EX)
            process_wallpaper(model, input_path, output_path, analysis_path)
    else:
        process_wallpaper(model, input_path, output_path, analysis_path)


if __name__ == "__main__":
    main()
