"""Inspect an internal recording or extract a sensor-size frame for landmark review."""
import argparse
from collections import Counter
import json
from pathlib import Path
import shutil
import subprocess


def events(folder):
    with (folder / "events.ndjson").open() as stream:
        for number, line in enumerate(stream, 1):
            try:
                yield json.loads(line)
            except json.JSONDecodeError:
                # A force-closed app or a copy in progress can leave a partial
                # final write. Never silently skip corruption in earlier lines.
                if not line.endswith("\n"):
                    return
                raise ValueError(f"Invalid event at line {number}") from None


def inspect(folder):
    manifest = json.loads((folder / "session.json").read_text())
    counts = Counter()
    lost_metadata = 0
    clips = []
    for event in events(folder):
        counts[event["kind"]] += 1
        if event["kind"] == "events_dropped":
            lost_metadata += event["count"]
        if event["kind"] == "video_segment_completed":
            clips.append({key: event[key] for key in
                          ("segment", "path", "frames", "firstSourceTime", "lastSourceTime")})
    return {"session": manifest["session"], "events": dict(counts), "lostMetadataEvents": lost_metadata,
            "completedClips": clips,
            "partialClips": len(list((folder / "video").glob("*.partial.mp4"))),
            "reviewPolicy": "Keep the whole session in one train/evaluation split."}


def extract(folder, segment, frame, output, ffmpeg="ffmpeg"):
    manifest = json.loads((folder / "session.json").read_text())
    clip = sample = None
    for event in events(folder):
        if event.get("segment") != segment:
            continue
        if event["kind"] == "video_segment_completed":
            clip = event
        elif event["kind"] == "video_frame" and event["index"] == frame:
            sample = event
    if clip is None or sample is None:
        raise ValueError("Choose a recorded frame index from a completed segment.")
    video = (folder / clip["path"]).resolve()
    if not video.is_relative_to(folder.resolve()) or not video.is_file():
        raise ValueError("The completed clip is missing or outside this session.")
    executable = shutil.which(ffmpeg)
    if executable is None:
        raise ValueError("Install FFmpeg before extracting recorded frames.")
    calibration = None
    distance = float("inf")
    for event in events(folder):
        if event["kind"] == "vision" and event.get("cameraId") == clip.get("cameraId"):
            delta = sample["captureHostTime"] - event["captureHostTime"]
            if 0 <= delta < distance:
                calibration, distance = event, delta
    output.mkdir(parents=True, exist_ok=False)
    image = output / "frame.png"
    subprocess.run([executable, "-v", "error", "-nostdin", "-n", "-i", str(video),
                    "-vf", f"select=eq(n\\,{frame})", "-fps_mode", "passthrough",
                    "-frames:v", "1", "-an", str(image)], check=True)
    if not image.is_file() or image.stat().st_size == 0:
        raise ValueError("FFmpeg did not produce the requested frame.")
    metadata = {"session": manifest["session"], "image": "frame.png", "reviewed": False,
                "points": [], "sourceCompression": "h264", "sourceVideo": clip["path"], "frameIndex": frame,
                "sourceTime": sample["sourceTime"], "captureHostTime": sample["captureHostTime"],
                "camera": (calibration or manifest).get("cameraName", "unknown"),
                "anchors": (calibration or {}).get("anchors", []),
                "calibrationTimeDistanceSeconds": distance if calibration else None}
    label = output / "frame.labels.json"
    label.write_text(json.dumps(metadata, indent=2, allow_nan=False))
    return label


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--segment", help="Completed segment ID to extract from")
    parser.add_argument("--frame", type=int, help="Zero-based written frame index")
    parser.add_argument("--output", type=Path, help="New private review directory")
    args = parser.parse_args()
    if any(value is not None for value in (args.segment, args.frame, args.output)):
        if args.segment is None or args.frame is None or args.output is None or args.frame < 0:
            parser.error("Extraction needs --segment, nonnegative --frame, and --output together.")
        print(extract(args.session, args.segment, args.frame, args.output))
    else:
        print(json.dumps(inspect(args.session), indent=2))


if __name__ == "__main__":
    main()
