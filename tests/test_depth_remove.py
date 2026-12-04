import importlib.util
import sys
import tempfile
import types
import unittest
from pathlib import Path
from unittest.mock import patch


SCRIPT = Path(__file__).parents[1] / "scripts" / "depth_remove.py"
SPEC = importlib.util.spec_from_file_location("depth_remove", SCRIPT)
depth_remove = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(depth_remove)


class FakeImage:
    def __init__(self, size):
        self.size = size
        self.thumbnail_size = None

    def seek(self, frame):
        self.frame = frame

    def thumbnail(self, size, resample):
        self.thumbnail_size = size
        width, height = self.size
        ratio = min(size[0] / width, size[1] / height, 1)
        self.size = (round(width * ratio), round(height * ratio))

    def save(self, path, format):
        Path(path).write_bytes(b"cutout")


class FakeSource:
    def __init__(self, image):
        self.image = image

    def __enter__(self):
        return self.image

    def __exit__(self, *_):
        return False


class DepthRemoveTests(unittest.TestCase):
    def test_downscales_large_input_and_writes_cutout(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            temp = Path(temp_dir)
            input_path = temp / "wallpaper.jpg"
            output_path = temp / "cutout.png"
            input_path.touch()
            image = FakeImage((7680, 4320))
            created_sessions = []

            class SessionOptions:
                pass

            def new_session(model, sess_opts):
                created_sessions.append(model)
                return object()

            def remove(image, session):
                self.assertEqual(image.size, (2048, 1152))
                return image

            onnxruntime = types.SimpleNamespace(SessionOptions=SessionOptions)
            rembg = types.SimpleNamespace(new_session=new_session, remove=remove)
            with (
                patch.dict(sys.modules, {"onnxruntime": onnxruntime, "rembg": rembg}),
                patch.object(depth_remove.Image, "open", return_value=FakeSource(image)),
                patch.object(depth_remove.os, "nice"),
            ):
                depth_remove.process_image("test-model", str(input_path), str(output_path))

            self.assertEqual(image.thumbnail_size, (2048, 2048))
            self.assertEqual(created_sessions, ["test-model"])
            self.assertTrue(output_path.is_file())

    def test_coordinator_completes_inference_before_analysis(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            temp = Path(temp_dir)
            input_path = temp / "wallpaper.jpg"
            output_path = temp / "cutout.png"
            analysis_path = temp / "cutout.json"
            input_path.touch()
            calls = []

            def run(command, **kwargs):
                calls.append(command)
                Path(command[-1]).touch()
                return types.SimpleNamespace(returncode=0)

            with patch.object(depth_remove.subprocess, "run", side_effect=run):
                depth_remove.process_wallpaper(
                    "test-model", str(input_path), str(output_path), str(analysis_path)
                )

            self.assertEqual(
                [Path(call[1]) for call in calls],
                [SCRIPT, SCRIPT.with_name("depth_analyse.py")],
            )
            self.assertEqual(calls[0][2], "--worker")
            self.assertTrue(output_path.is_file())
            self.assertTrue(analysis_path.is_file())

    def test_cached_outputs_skip_model_loading_and_analysis(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            temp = Path(temp_dir)
            input_path = temp / "wallpaper.jpg"
            output_path = temp / "cutout.png"
            analysis_path = temp / "cutout.json"
            input_path.touch()
            output_path.touch()
            analysis_path.touch()

            with patch.object(depth_remove.subprocess, "run") as run:
                depth_remove.process_wallpaper(
                    "test-model", str(input_path), str(output_path), str(analysis_path)
                )

            run.assert_not_called()

    def test_existing_cutout_runs_only_missing_analysis(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            temp = Path(temp_dir)
            input_path = temp / "wallpaper.jpg"
            output_path = temp / "cutout.png"
            analysis_path = temp / "cutout.json"
            input_path.touch()
            output_path.touch()
            calls = []

            def run(command, **kwargs):
                calls.append(command)
                Path(command[-1]).touch()
                return types.SimpleNamespace(returncode=0)

            with patch.object(depth_remove.subprocess, "run", side_effect=run):
                depth_remove.process_wallpaper(
                    "test-model", str(input_path), str(output_path), str(analysis_path)
                )

            self.assertEqual(len(calls), 1)
            self.assertEqual(Path(calls[0][1]), SCRIPT.with_name("depth_analyse.py"))
            self.assertTrue(analysis_path.is_file())


if __name__ == "__main__":
    unittest.main()
