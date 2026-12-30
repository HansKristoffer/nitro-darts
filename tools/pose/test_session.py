"""Exercise extraction against a real encoded clip, without private gameplay data."""
import json
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import unittest

from session import events, extract, inspect


@unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg required for video extraction checks")
class RecordingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / "video").mkdir()
        (self.root / "session.json").write_text(json.dumps({"session": "original-session", "cameraName": "test"}))
        for index, rgb in enumerate([(255, 0, 0), (0, 255, 0), (0, 0, 255)]):
            (self.root / f"{index}.ppm").write_bytes(b"P6\n32 24\n255\n" + bytes(rgb) * (32 * 24))
        subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-framerate", "5", "-i", str(self.root / "%d.ppm"),
                        "-c:v", "libx264", "-pix_fmt", "yuv420p", str(self.root / "video/clip.mp4")], check=True)
        self.timeline = [
            {"kind": "vision", "cameraId": "camera", "captureHostTime": 10.0, "anchors": [[0.1, 0.2]]},
            {"kind": "vision", "cameraId": "other-camera", "captureHostTime": 10.19, "anchors": [[0.8, 0.9]]},
            {"kind": "video_frame", "segment": "clip", "index": 1, "sourceTime": 50.2, "captureHostTime": 10.2},
            {"kind": "vision", "cameraId": "camera", "captureHostTime": 10.21, "anchors": [[0.5, 0.6]]},
            {"kind": "video_frame_dropped", "sourceTime": 50.3},
            {"kind": "video_segment_completed", "segment": "clip", "path": "video/clip.mp4", "frames": 3,
             "cameraId": "camera", "firstSourceTime": 50.0, "lastSourceTime": 50.4},
        ]
        self.write_events()

    def write_events(self):
        (self.root / "events.ndjson").write_text("".join(json.dumps(row) + "\n" for row in self.timeline))

    def test_extract_keeps_frame_identity_dimensions_and_original_session_split(self):
        target = self.root / "review"
        label = extract(self.root, "clip", 1, target)
        metadata = json.loads(label.read_text())
        self.assertEqual(metadata["session"], "original-session")
        self.assertFalse(metadata["reviewed"])
        self.assertEqual(metadata["points"], [])
        self.assertEqual(metadata["anchors"], [[0.1, 0.2]])
        self.assertEqual(metadata["sourceTime"], 50.2)
        self.assertEqual(struct.unpack(">II", (target / "frame.png").read_bytes()[16:24]), (32, 24))
        rgb = subprocess.check_output(["ffmpeg", "-v", "error", "-i", str(target / "frame.png"),
                                       "-f", "rawvideo", "-pix_fmt", "rgb24", "-"])
        self.assertGreater(rgb[1], 200)  # Frame 1 is green, not red or blue.
        self.assertLess(rgb[0], 30)
        with self.assertRaises(FileExistsError):
            extract(self.root, "clip", 1, target)
        with self.assertRaises(ValueError):
            extract(self.root, "clip", 99, self.root / "absent-frame")

    def test_inspection_tracks_gaps_and_tolerates_only_a_truncated_last_event(self):
        with (self.root / "events.ndjson").open("a") as stream:
            stream.write('{"kind":')
        result = inspect(self.root)
        self.assertEqual(result["events"]["video_frame_dropped"], 1)
        self.assertEqual(len(result["completedClips"]), 1)
        self.assertEqual(len(list(events(self.root))), len(self.timeline))
        with (self.root / "events.ndjson").open("a") as stream:
            stream.write("\n")
        with self.assertRaises(ValueError):
            list(events(self.root))

    def test_uncalibrated_frames_do_not_inherit_stale_geometry(self):
        self.timeline.insert(1, {"kind": "vision", "cameraId": "camera", "captureHostTime": 10.1, "anchors": []})
        self.write_events()
        metadata = json.loads(extract(self.root, "clip", 1, self.root / "uncalibrated").read_text())
        self.assertEqual(metadata["anchors"], [])


if __name__ == "__main__":
    unittest.main()
