// Stand-ins for the two generated Nitro value types. The detector itself is
// compiled directly from the app sources, without UIKit or a Nitro runtime.
struct CalibrationPoint: Sendable {
  let normX, normY: Double
}

struct DartHitEvent: Sendable {
  let id: Double
  let label: String
  let segment, multiplier, score, xMm, yMm, rMm, angleDeg, normX, normY, confidence, diffPixels: Double
}
