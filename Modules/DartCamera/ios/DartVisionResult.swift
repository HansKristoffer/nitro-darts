internal import Foundation

internal struct DartVisionMarker: Sendable {
  let hit: DartHitEvent
  let tipNormX: Double
  let tipNormY: Double
  let tailNormX: Double
  let tailNormY: Double
  var pose: DartPose? = nil
}
