#!/usr/bin/env bash
# Replay real webcam sessions: run.sh DATASET TIPS [replay.py options]
set -euo pipefail
cd "$(dirname "$0")/../../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Modules/DartCamera/ios
swiftc -O -whole-module-optimization -num-threads 8 -static-stdlib \
  "$src"/Dart{ArrivalModel,ArrivalDetector,NumberRing,TipMatcher,Training,FrameHistory,Pose,RingCalibration,TipDetector,FrameBuffer,Homography,BoardScorer,VisionResult,VisionEngine}.swift \
  tests/vision/Types.swift tests/vision/real/main.swift -o "$work/replay"
"${PYTHON:-python3}" tests/vision/real/replay.py "$1" "$2" "$work/replay" "${@:3}"
