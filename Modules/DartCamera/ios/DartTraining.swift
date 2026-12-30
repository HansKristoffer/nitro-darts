internal import Foundation
internal import Dispatch

/// All frames and coordinates are in sensor orientation. Only reviewed
/// landmarks are used by the trainer. A score edit alone is not a tip label.
internal struct DartTrainingExample {
  let marker: DartVisionMarker
  let before, after: DartFrameBuffer
  let anchors: [CalibrationPoint]
  let samples: [DartFrameHistory.Sample]
  let grid: DartMotionGrid
  let motionThreshold: Double
  let diffThreshold: Int

  func files(session: String, camera: String, settings: [String: Double] = [:],
             encode: (DartFrameBuffer) throws -> Data) throws -> [String: Data] {
    var files = ["before.png": try encode(before), "after.png": try encode(after)]
    let points = marker.pose.map { [$0.points.map { [$0.x, $0.y] }] } ?? []
    let w = (grid.width + grid.step - 1) / grid.step
    let h = (grid.height + grid.step - 1) / grid.step
    var times: [[Double]] = []
    let end = samples.last?.time ?? 0
    // Keep at most eight board-only motion previews, including the last frame.
    for index in stride(from: samples.count - 1, through: 0, by: -max(1, (samples.count + 7) / 8)).reversed() {
      let sample = samples[index]
      guard sample.luma.count == grid.sampleCount else { continue }
      var pixels = [UInt8](repeating: 0, count: w * h)
      for j in grid.pixelIndices.indices {
        pixels[(Int(grid.ys[j]) / grid.step) * w + Int(grid.xs[j]) / grid.step] = sample.luma[j]
      }
      var data = Data("P5\n\(w) \(h)\n255\n".utf8)
      data.append(contentsOf: pixels)
      files["motion-\(times.count).pgm"] = data
      times.append([sample.time - end, sample.motion])
    }
    let metadata: [String: Any] = [
      "session": session, "image": "after.png", "reviewed": false, "points": points,
      "camera": camera, "settings": settings, "width": after.width, "height": after.height,
      "anchors": anchors.map { [$0.normX, $0.normY] },
      "motion": times, "motionThreshold": motionThreshold, "diffThreshold": diffThreshold,
      "prediction": marker.hit.label, "confidence": marker.hit.confidence,
      "tip": [marker.tipNormX * Double(after.width), marker.tipNormY * Double(after.height)]
    ]
    files["throw.labels.json"] = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
    return files
  }
}

/// A manual reference recapture is valuable evidence of a missed dart or a
/// stuck visit. Preserve the old reference before recovery destroys that state.
/// These files deliberately have no training-label filename.
internal struct DartTrainingDiagnostic {
  let state: String
  let settings: [String: Double]
  let motion: Double
  let diffPixels: Int
  let markers: [DartVisionMarker]
  let present: [Bool]
  let anchors: [CalibrationPoint]
  let empty, before, current: DartFrameBuffer

  func files(session: String, camera: String,
             encode: (DartFrameBuffer) throws -> Data) throws -> [String: Data] {
    let metadata: [String: Any] = [
      "kind": "nitro-darts-diagnostic-v1", "reason": "reference_recapture",
      "session": session, "camera": camera, "state": state,
      "settings": settings,
      "motionScore": motion, "diffPixels": diffPixels,
      "width": current.width, "height": current.height,
      "anchors": anchors.map { [$0.normX, $0.normY] },
      "tracks": markers.enumerated().map { index, marker -> [String: Any] in
        ["id": marker.hit.id, "prediction": marker.hit.label,
         "present": index < present.count && present[index],
         "tipNorm": [marker.tipNormX, marker.tipNormY],
         "tailNorm": [marker.tailNormX, marker.tailNormY],
         "boardMm": [marker.hit.xMm, marker.hit.yMm]]
      }
    ]
    return ["empty.png": try encode(empty), "before.png": try encode(before),
            "current.png": try encode(current),
            "diagnostic.json": try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])]
  }
}

internal final class DartTrainingStore {
  private let session = UUID().uuidString
  private let queue = DispatchQueue(label: "com.nitrodarts.training", qos: .utility)
  private let slots = DispatchSemaphore(value: 2)
  private let root: URL
  private let limit = 512 * 1024 * 1024
  private let report: (String) -> Void

  init(root: URL, report: @escaping (String) -> Void) {
    self.root = root
    self.report = report
  }

  private func directory(_ id: Double) -> URL {
    root.appendingPathComponent(session).appendingPathComponent("dart-\(Int(id))")
  }

  func capture(_ example: DartTrainingExample, camera: String, settings: [String: Double] = [:],
               encode: @escaping (DartFrameBuffer) throws -> Data) {
    write(to: directory(example.marker.hit.id)) {
      try example.files(session: self.session, camera: camera, settings: settings, encode: encode)
    }
  }

  func capture(_ diagnostic: DartTrainingDiagnostic, camera: String,
               encode: @escaping (DartFrameBuffer) throws -> Data) {
    let folder = root.appendingPathComponent(session).appendingPathComponent("issue-\(UUID().uuidString)")
    write(to: folder) { try diagnostic.files(session: self.session, camera: camera, encode: encode) }
  }

  private func write(to folder: URL, files: @escaping () throws -> [String: Data]) {
    guard slots.wait(timeout: .now()) == .success else {
      report("Training writer busy. Skipped this example.")
      return
    }
    queue.async { [self] in
      defer { slots.signal() }
      let fm = FileManager.default
      do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        var used = 0
        if let urls = fm.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey]) {
          for case let file as URL in urls {
            used += try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
          }
        }
        let files = try files()
        guard used + files.values.reduce(0, { $0 + $1.count }) <= limit else {
          report("Training folder full. Move examples out of Files → NitroDarts to resume.")
          return
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in files {
          try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
      } catch {
        report("Training capture failed: \(error.localizedDescription)")
      }
    }
  }

  func correct(id: Double, label: String, completion: (() -> Void)? = nil) {
    guard id.isFinite, id > 0, id < Double(Int.max) else { return }
    queue.async { [self] in
      defer { completion?() }
      let url = directory(id).appendingPathComponent("throw.labels.json")
      guard FileManager.default.fileExists(atPath: url.path) else { return }
      do {
        guard var metadata = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else { return }
        metadata["correctedScore"] = label
        try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
          .write(to: url, options: .atomic)
      } catch { report("Saving training correction failed: \(error.localizedDescription)") }
    }
  }
}
