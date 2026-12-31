#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
src=Modules/DartCamera/ios
flags=(-O -whole-module-optimization -num-threads 8)
if [[ ${1:-} == --baseline ]]; then
  shift
  # The first revision embedded CoreVideo in the buffer type. Strip just
  # that initializer and replay the old pixel sampling in the test harness.
  for name in DartFrameBuffer DartHomography DartBoardScorer DartVisionResult DartVisionEngine; do
    git show "34ed09a:$src/$name.swift" | sed '/internal import CoreVideo/d; /init?(pixelBuffer:/,/^  }/d' > "$work/$name.swift"
  done
  src=$work
  flags+=(-D LEGACY)
else
  flags+=("$src/DartArrivalModel.swift" "$src/DartArrivalDetector.swift" "$src/DartTipMatcher.swift" "$src/DartNumberRing.swift" "$src/DartTraining.swift" "$src/DartFrameHistory.swift" "$src/DartPose.swift" "$src/DartRingCalibration.swift" "$src/DartTipDetector.swift")
fi
swiftc "${flags[@]}" "$src"/Dart{FrameBuffer,Homography,BoardScorer,VisionResult,VisionEngine}.swift \
  tests/vision/{Types,RecoveryChecks,LearnedChecks,TrainingChecks,main}.swift -o "$work/replay"
"$work/replay" "$@"
