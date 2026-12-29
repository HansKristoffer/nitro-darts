internal import AVFoundation
internal import QuartzCore
internal import UIKit

internal final class DartBoardOverlayLayer: CALayer {
  private let gridLayer = CAShapeLayer()
  private let anchorsLayer = CAShapeLayer()
  private let shaftsLayer = CAShapeLayer()
  private let tipsLayer = CAShapeLayer()

  override init() {
    super.init()
    configureLayers()
  }

  override init(layer: Any) {
    super.init(layer: layer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func configureLayers() {
    gridLayer.strokeColor = UIColor(red: 0.15, green: 0.92, blue: 0.96, alpha: 0.85).cgColor
    gridLayer.fillColor = UIColor.clear.cgColor
    gridLayer.lineWidth = 1.5

    anchorsLayer.strokeColor = UIColor(red: 1.0, green: 0.78, blue: 0.15, alpha: 0.95).cgColor
    anchorsLayer.fillColor = UIColor(red: 1.0, green: 0.78, blue: 0.15, alpha: 0.25).cgColor
    anchorsLayer.lineWidth = 2.0

    shaftsLayer.strokeColor = UIColor(red: 0.35, green: 0.95, blue: 0.45, alpha: 0.9).cgColor
    shaftsLayer.fillColor = UIColor.clear.cgColor
    shaftsLayer.lineWidth = 2.5
    shaftsLayer.lineCap = .round

    tipsLayer.strokeColor = UIColor.white.cgColor
    tipsLayer.fillColor = UIColor(red: 1.0, green: 0.24, blue: 0.24, alpha: 0.95).cgColor
    tipsLayer.lineWidth = 2.0

    addSublayer(gridLayer)
    addSublayer(anchorsLayer)
    addSublayer(shaftsLayer)
    addSublayer(tipsLayer)
  }

  func update(
    previewLayer: AVCaptureVideoPreviewLayer,
    homography: DartHomography?,
    markers: [DartVisionMarker],
    frameSize: CGSize,
    visible: Bool
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    defer { CATransaction.commit() }

    isHidden = !visible
    gridLayer.frame = bounds
    anchorsLayer.frame = bounds
    shaftsLayer.frame = bounds
    tipsLayer.frame = bounds

    guard visible else { return }

    let gridPath = UIBezierPath()
    let anchorsPath = UIBezierPath()

    if let h = homography {
      let radii = [
        DartBoardScorer.innerBullRadiusMm,
        DartBoardScorer.outerBullRadiusMm,
        DartBoardScorer.innerTrebleRadiusMm,
        DartBoardScorer.outerTrebleRadiusMm,
        DartBoardScorer.innerDoubleRadiusMm,
        DartBoardScorer.outerDoubleRadiusMm,
      ]
      let segments = 72
      for radius in radii {
        var started = false
        for s in 0...segments {
          let rad = Double(s) * 2.0 * Double.pi / Double(segments)
          if let norm = h.boardToNorm(xMm: radius * cos(rad), yMm: radius * sin(rad)) {
            let pt = previewLayer.layerPointConverted(
              fromCaptureDevicePoint: CGPoint(x: norm.normX, y: norm.normY)
            )
            if !started {
              gridPath.move(to: pt)
              started = true
            } else {
              gridPath.addLine(to: pt)
            }
          }
        }
      }

      for k in 0..<20 {
        let deg = -99.0 + Double(k) * 18.0
        let rad = deg * Double.pi / 180.0
        if
          let p1 = h.boardToNorm(
            xMm: DartBoardScorer.outerBullRadiusMm * cos(rad),
            yMm: DartBoardScorer.outerBullRadiusMm * sin(rad)
          ),
          let p2 = h.boardToNorm(
            xMm: DartBoardScorer.outerDoubleRadiusMm * cos(rad),
            yMm: DartBoardScorer.outerDoubleRadiusMm * sin(rad)
          )
        {
          let lp1 = previewLayer.layerPointConverted(
            fromCaptureDevicePoint: CGPoint(x: p1.normX, y: p1.normY)
          )
          let lp2 = previewLayer.layerPointConverted(
            fromCaptureDevicePoint: CGPoint(x: p2.normX, y: p2.normY)
          )
          gridPath.move(to: lp1)
          gridPath.addLine(to: lp2)
        }
      }

      for pt in h.anchorPoints {
        let lp = previewLayer.layerPointConverted(
          fromCaptureDevicePoint: CGPoint(x: pt.normX, y: pt.normY)
        )
        anchorsPath.append(
          UIBezierPath(ovalIn: CGRect(x: lp.x - 8, y: lp.y - 8, width: 16, height: 16))
        )
      }
    }

    let shaftsPath = UIBezierPath()
    let tipsPath = UIBezierPath()
    for m in markers {
      let tipPt = previewLayer.layerPointConverted(
        fromCaptureDevicePoint: CGPoint(x: m.tipNormX, y: m.tipNormY)
      )
      let tailPt = previewLayer.layerPointConverted(
        fromCaptureDevicePoint: CGPoint(x: m.tailNormX, y: m.tailNormY)
      )
      if let pose = m.pose, frameSize.width > 0, frameSize.height > 0 {
        for p in [pose.barrel, pose.shaft, pose.flight] {
          let point = previewLayer.layerPointConverted(fromCaptureDevicePoint:
            CGPoint(x: p.x / frameSize.width, y: p.y / frameSize.height))
          shaftsPath.append(UIBezierPath(ovalIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)))
        }
      }
      shaftsPath.move(to: tailPt)
      shaftsPath.addLine(to: tipPt)
      tipsPath.append(
        UIBezierPath(ovalIn: CGRect(x: tipPt.x - 6, y: tipPt.y - 6, width: 12, height: 12))
      )
    }

    gridLayer.path = gridPath.cgPath
    anchorsLayer.path = anchorsPath.cgPath
    shaftsLayer.path = shaftsPath.cgPath
    tipsLayer.path = tipsPath.cgPath
  }
}
