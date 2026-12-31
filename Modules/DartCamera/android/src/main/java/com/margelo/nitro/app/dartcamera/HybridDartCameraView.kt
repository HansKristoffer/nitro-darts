package com.margelo.nitro.app.dartcamera

import android.graphics.Color
import android.view.View
import com.margelo.nitro.core.Callback
import com.margelo.nitro.core.Promise
import com.margelo.nitro.renderer.AndroidHost
import com.margelo.nitro.renderer.NativeView
import com.margelo.nitro.renderer.ViewOperations
import com.margelo.nitro.renderer.ViewState

class HybridDartCameraView private constructor(
  private val placeholderView: View,
  override val nativeState: ViewState,
) : HybridDartCameraViewSpec(), NativeView, ViewOperations by nativeState {
  override var deviceId: String = ""
  override var running: Boolean = true
  override var collectTrainingData: Boolean = false
  override fun recordCorrection(dartId: Double, label: String) {}
  override fun recordTrainingEvent(event: String, payload: String) {}
  override var autoDetectEnabled: Boolean = true
  override var autoRealignEnabled: Boolean = true
  override var showOverlay: Boolean = true
  override var lockCameraControls: Boolean = true
  override var motionThreshold: Double = 0.015
  override var diffThreshold: Double = 28.0
  override var onDartDetected: Callback<(hit: DartHitEvent) -> Unit>? = null
  override var onBoardCleared: Callback<() -> Unit>? = null
  override var onCalibrationUpdated:
    Callback<(points: Array<CalibrationPoint>, driftPx: Double) -> Unit>? = null
  override var onTapPoint: Callback<(normX: Double, normY: Double) -> Unit>? = null
  override var onDebugStats: Callback<(stats: CameraDebugStats) -> Unit>? = null
  override var onCameraError: Callback<(message: String) -> Unit>? = null

  override fun setCalibrationPoints(points: Array<CalibrationPoint>): Boolean = false

  override fun getCalibrationPoints(): Array<CalibrationPoint> = emptyArray()

  override fun autoCalibrateBoard(): Promise<AutoCalibration> =
    Promise.resolved(AutoCalibration(emptyArray(), false))

  override fun locateBoard(): Promise<AutoCalibration> =
    Promise.resolved(AutoCalibration(emptyArray(), false))

  override fun clearCalibration() {}

  override fun captureReference(): Promise<Boolean> = Promise.resolved(false)

  override fun detectNow(): Promise<Boolean> = Promise.resolved(false)

  override fun resetVisit() {}

  override fun scoreNormalizedPoint(normX: Double, normY: Double): DartHitEvent =
    DartHitEvent(
      id = 0.0,
      label = "UNSUPPORTED",
      segment = 0.0,
      multiplier = 0.0,
      score = 0.0,
      xMm = 0.0,
      yMm = 0.0,
      rMm = 0.0,
      angleDeg = 0.0,
      normX = normX,
      normY = normY,
      confidence = 0.0,
      diffPixels = 0.0,
    )

  override fun saveVisitPhoto(caption: String, metadataJson: String): Promise<Boolean> =
    Promise.resolved(false)

  init {
    nativeState.bind(this)
  }

  companion object : HybridDartCameraViewSpec.Companion {
    override fun constructor(): HybridDartCameraView {
      val view = View(AndroidHost.context).apply { setBackgroundColor(Color.BLACK) }
      return HybridDartCameraView(view, ViewState(view))
    }
  }
}
