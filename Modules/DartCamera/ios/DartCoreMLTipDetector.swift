internal import Foundation
#if canImport(CoreML) && canImport(Vision) && canImport(CoreGraphics)
  internal import CoreML
  internal import Vision
  internal import CoreGraphics
  #if canImport(CoreVideo)
    internal import CoreVideo
  #endif

  /// Runs the bundled YOLO11n CoreML dart-tip detector (`DartTipDetector.mlmodelc`) on the
  /// Apple Neural Engine. Returns normalized image coordinates `(normX, normY)` in top-left
  /// origin `[0, 1] x [0, 1]` matching `DartHomography`.
  internal final class DartCoreMLTipDetector: DartMLTipDetecting {
    private let vnModel: VNCoreMLModel?
    private let minConfidence: Float

    init(modelURL: URL? = nil, minConfidence: Float = 0.25) {
      self.minConfidence = minConfidence
      let resolvedURL =
        modelURL
        ?? Self.findBundledModelURL()
      guard let url = resolvedURL else {
        self.vnModel = nil
        return
      }
      do {
        let config = MLModelConfiguration()
        config.computeUnits = .all
        let mlModel = try MLModel(contentsOf: url, configuration: config)
        let vnModel = try VNCoreMLModel(for: mlModel)
        // Boxes are a fixed size around each tip, so the default overlap limit
        // of 0.5 merges darts that land about 1 cm apart.
        vnModel.featureProvider = try MLDictionaryFeatureProvider(dictionary: [
          "iouThreshold": 0.7, "confidenceThreshold": Double(minConfidence),
        ])
        self.vnModel = vnModel
      } catch {
        self.vnModel = nil
      }
    }

    var isReady: Bool { vnModel != nil }

    private static func findBundledModelURL() -> URL? {
      #if SWIFT_PACKAGE
        if let url = Bundle.module.url(forResource: "DartTipDetector", withExtension: "mlmodelc") {
          return url
        }
        if let url = Bundle.module.url(
          forResource: "DartTipDetector", withExtension: "mlmodelc", subdirectory: "Resources")
        {
          return url
        }
      #endif
      if let url = Bundle.main.url(forResource: "DartTipDetector", withExtension: "mlmodelc") {
        return url
      }
      return nil
    }

    func detectTips(from source: any DartFrameSource) -> [DartMLTipCandidate]? {
      guard let vnModel else { return nil }

      let handler: VNImageRequestHandler
      #if canImport(CoreVideo)
        if let camFrame = source as? DartCameraFrame {
          handler = VNImageRequestHandler(cvPixelBuffer: camFrame.pixelBuffer, options: [:])
        } else if let full = source.fullResolution(), let cgImage = Self.makeCGImage(from: full) {
          handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        } else {
          return nil
        }
      #else
        guard let full = source.fullResolution(), let cgImage = Self.makeCGImage(from: full) else {
          return nil
        }
        handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
      #endif

      let request = VNCoreMLRequest(model: vnModel)
      // Ultralytics CoreML export expects letterbox/aspect-fit scaling; Vision automatically
      // maps bounding boxes back into [0, 1] of the full source image (bottom-left origin).
      request.imageCropAndScaleOption = .scaleFit

      do {
        try handler.perform([request])
      } catch {
        return nil
      }

      guard let observations = request.results as? [VNRecognizedObjectObservation] else {
        return nil
      }

      var tips = [DartMLTipCandidate]()
      tips.reserveCapacity(observations.count)
      for obs in observations {
        guard obs.confidence >= minConfidence else { continue }
        let box = obs.boundingBox
        let normX = Double(box.midX)
        // Vision uses bottom-left origin; DartHomography uses top-left origin.
        let normY = Double(1.0 - box.midY)
        guard normX >= 0, normX <= 1, normY >= 0, normY <= 1 else { continue }
        tips.append(
          DartMLTipCandidate(
            normX: normX,
            normY: normY,
            confidence: Double(obs.confidence)))
      }
      tips.sort { $0.confidence > $1.confidence }
      return tips
    }

    private static func makeCGImage(from frame: DartFrameBuffer) -> CGImage? {
      let w = frame.width
      let h = frame.height
      var rgba = [UInt8](repeating: 255, count: w * h * 4)
      frame.rgb.withUnsafeBufferPointer { src in
        rgba.withUnsafeMutableBufferPointer { dst in
          guard let sb = src.baseAddress, let db = dst.baseAddress else { return }
          for i in 0..<(w * h) {
            db[i * 4] = sb[i * 3]
            db[i * 4 + 1] = sb[i * 3 + 1]
            db[i * 4 + 2] = sb[i * 3 + 2]
          }
        }
      }
      let data = Data(rgba)
      guard let provider = CGDataProvider(data: data as CFData) else { return nil }
      return CGImage(
        width: w,
        height: h,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: w * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent)
    }
  }
#endif
