internal import CoreGraphics
internal import Foundation
internal import ImageIO
internal import Photos
internal import UIKit
internal import UniformTypeIdentifiers

/// Exports the settled dartboard frame to the iPad Photos library with:
/// 1. 100% untouched raw camera pixels in the top `width x height` region (usable directly for CV replay)
/// 2. A compact caption strip appended BELOW the image showing detected vs corrected scores
/// 3. Full JSON metadata (calibration anchors, tips, detected & corrected labels) in EXIF UserComment
internal enum DartPhotoExporter {
  static func saveVisitPhoto(
    frame: DartFrameBuffer,
    caption: String,
    metadataJson: String,
    completion: @escaping (Bool) -> Void
  ) {
    guard let jpegData = encodeAnnotatedTrainingJPEG(
      frame: frame, caption: caption, metadataJson: metadataJson)
    else {
      completion(false)
      return
    }

    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        completion(false)
        return
      }
      PHPhotoLibrary.shared().performChanges({
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: .photo, data: jpegData, options: nil)
      }) { success, _ in
        completion(success)
      }
    }
  }

  private static func encodeAnnotatedTrainingJPEG(
    frame: DartFrameBuffer,
    caption: String,
    metadataJson: String
  ) -> Data? {
    guard let rawImage = makeCGImage(from: frame) else { return nil }
    let width = frame.width
    let height = frame.height
    let footerHeight = max(64, Int(round(Double(height) * 0.08)))
    let totalHeight = height + footerHeight

    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(
      size: CGSize(width: width, height: totalHeight),
      format: format
    )

    let composed = renderer.image { ctx in
      let cg = ctx.cgContext
      // Draw untouched raw camera pixels in the top (0..<height) region
      UIImage(cgImage: rawImage).draw(in: CGRect(x: 0, y: 0, width: width, height: height))

      // Draw compact dark footer strip BELOW the raw frame
      cg.setFillColor(UIColor(red: 0.07, green: 0.09, blue: 0.12, alpha: 1.0).cgColor)
      cg.fill(CGRect(x: 0, y: height, width: width, height: footerHeight))

      let fontSize = max(18.0, Double(footerHeight) * 0.34)
      let attrs: [NSAttributedString.Key: Any] = [
        .font: UIFont.monospacedSystemFont(ofSize: CGFloat(fontSize), weight: .semibold),
        .foregroundColor: UIColor(red: 0.94, green: 0.96, blue: 0.98, alpha: 1.0),
      ]
      let textRect = CGRect(
        x: 24,
        y: height + Int((Double(footerHeight) - fontSize * 1.35) * 0.5),
        width: max(100, width - 48),
        height: footerHeight
      )
      (caption as NSString).draw(in: textRect, withAttributes: attrs)
    }

    guard let outCGImage = composed.cgImage else { return nil }
    let data = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else {
      return nil
    }

    let properties: [CFString: Any] = [
      kCGImageDestinationLossyCompressionQuality: 0.92,
      kCGImagePropertyExifDictionary: [
        kCGImagePropertyExifUserComment: metadataJson
      ],
      kCGImagePropertyTIFFDictionary: [
        kCGImagePropertyTIFFImageDescription: caption
      ],
    ]
    CGImageDestinationAddImage(dest, outCGImage, properties as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return data as Data
  }

  static func trainingPNG(_ frame: DartFrameBuffer) throws -> Data {
    let output = NSMutableData()
    guard let image = makeCGImage(from: frame),
      let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    return output as Data
  }

  private static func makeCGImage(from frame: DartFrameBuffer) -> CGImage? {
    let width = frame.width
    let height = frame.height
    let pixelCount = width * height
    guard frame.rgb.count >= pixelCount * 3 else { return nil }

    var rgba = [UInt8](repeating: 255, count: pixelCount * 4)
    frame.rgb.withUnsafeBufferPointer { srcPtr in
      rgba.withUnsafeMutableBufferPointer { dstPtr in
        guard let sb = srcPtr.baseAddress, let db = dstPtr.baseAddress else { return }
        for i in 0..<pixelCount {
          let s3 = i * 3
          let d4 = i * 4
          db[d4] = sb[s3]
          db[d4 + 1] = sb[s3 + 1]
          db[d4 + 2] = sb[s3 + 2]
        }
      }
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
    guard let provider = CGDataProvider(data: Data(rgba) as CFData) else { return nil }
    return CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: width * 4,
      space: colorSpace,
      bitmapInfo: bitmapInfo,
      provider: provider,
      decode: nil,
      shouldInterpolate: false,
      intent: .defaultIntent
    )
  }
}
