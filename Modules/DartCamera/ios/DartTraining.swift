internal import Foundation
internal import Dispatch

/// All frames and coordinates are in sensor orientation. Only reviewed
/// landmarks are used by the trainer. A score edit alone is not a tip label.
internal struct DartTrainingExample {
  let marker: DartVisionMarker
  let frameHostTime: Double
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
      "frameHostTime": frameHostTime,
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
  let frameHostTime: Double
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
      "frameHostTime": frameHostTime,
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
  static let reserveBytes: Int64 = 2 * 1024 * 1024 * 1024
  let session = UUID().uuidString
  let root: URL
  var sessionDirectory: URL { root.appendingPathComponent(session) }
  private let queue = DispatchQueue(label: "com.nitrodarts.training", qos: .utility)
  private let slots = DispatchSemaphore(value: 2)
  private let eventSlots = DispatchSemaphore(value: 512)
  private let lossLock = NSLock()
  private var lostEvents = 0
  private let reserve: Int64
  private let availableBytes: (URL) throws -> Int64
  private let report: (String) -> Void
  private var events: FileHandle?
  private var reference: String?

  init(root: URL, reserveBytes: Int64 = DartTrainingStore.reserveBytes,
       availableBytes: @escaping (URL) throws -> Int64 = DartTrainingStore.freeBytes,
       report: @escaping (String) -> Void) {
    self.root = root
    self.reserve = reserveBytes
    self.availableBytes = availableBytes
    self.report = report
  }

  deinit { try? events?.close() }

  static func freeBytes(at url: URL) throws -> Int64 {
    let attributes = try FileManager.default.attributesOfFileSystem(forPath: url.path)
    guard let bytes = attributes[.systemFreeSize] as? NSNumber else {
      throw CocoaError(.fileReadUnknown)
    }
    return bytes.int64Value
  }

  func hasRecordingSpace(for bytes: Int64 = 0) -> Bool {
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      return try availableBytes(root) - reserve >= bytes
    } catch { return false }
  }

  func begin(metadata: [String: Any], resources: [URL] = []) {
    queue.async { [self] in
      do {
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        let manifest = sessionDirectory.appendingPathComponent("session.json")
        if !FileManager.default.fileExists(atPath: manifest.path) {
          var fields = metadata
          fields["schema"] = "nitro-darts-session-v1"
          fields["session"] = session
          fields["createdAt"] = ISO8601DateFormatter().string(from: Date())
          fields["reserveBytes"] = reserve
          fields["videoCoordinates"] = "unrotated sensor pixels, no overlays or audio"
          try JSONSerialization.data(withJSONObject: fields, options: [.prettyPrinted, .sortedKeys])
            .write(to: manifest, options: .atomic)
        }
        // Bundle the exact model resources used during this session. Never
        // replace these if collection is toggled off and back on.
        if hasRecordingSpace(for: 16 * 1024 * 1024) {
          let models = sessionDirectory.appendingPathComponent("Models")
          try FileManager.default.createDirectory(at: models, withIntermediateDirectories: true)
          for resource in resources {
            let target = models.appendingPathComponent(resource.lastPathComponent)
            if !FileManager.default.fileExists(atPath: target.path) {
              let temporary = models.appendingPathComponent(".\(resource.lastPathComponent)-\(UUID().uuidString)")
              try FileManager.default.copyItem(at: resource, to: temporary)
              try FileManager.default.moveItem(at: temporary, to: target)
            }
          }
          appendEvent("models_saved", fields: ["files": resources.map { "Models/\($0.lastPathComponent)" }])
        } else {
          appendEvent("models_skipped", fields: ["reason": "low_disk_space"])
        }
      } catch {
        appendEvent("session_setup_error", fields: ["error": error.localizedDescription])
        report("Training session setup failed: \(error.localizedDescription)")
      }
    }
    recordEvent("collection_started", fields: metadata)
  }

  func recordEvent(_ kind: String, fields: [String: Any] = [:]) {
    guard eventSlots.wait(timeout: .now()) == .success else {
      lossLock.lock(); lostEvents += 1; lossLock.unlock()
      return
    }
    // Capture the clock at the call site, before PNG encoding can delay I/O.
    let time = ProcessInfo.processInfo.systemUptime
    let wallTime = ISO8601DateFormatter().string(from: Date())
    queue.async { [self] in
      defer { eventSlots.signal() }
      recordEventLoss()
      appendEvent(kind, fields: fields, hostTime: time, wallTime: wallTime)
    }
  }

  private func recordEventLoss() {
    lossLock.lock()
    let count = lostEvents
    lostEvents = 0
    lossLock.unlock()
    if count > 0 { appendEvent("events_dropped", fields: ["count": count, "reason": "metadata_queue_busy"]) }
  }

  private func appendEvent(_ kind: String, fields: [String: Any],
                           hostTime: Double = ProcessInfo.processInfo.systemUptime,
                           wallTime: String = ISO8601DateFormatter().string(from: Date())) {
    do {
      if events == nil {
        try FileManager.default.createDirectory(at: sessionDirectory, withIntermediateDirectories: true)
        let url = sessionDirectory.appendingPathComponent("events.ndjson")
        if !FileManager.default.fileExists(atPath: url.path) {
          guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
          }
        }
        let handle = try FileHandle(forWritingTo: url)
        try handle.seekToEnd()
        events = handle
      }
      var event = fields
      event["kind"] = kind
      event["hostTime"] = hostTime
      event["wallTime"] = wallTime
      event["session"] = session
      var data = try JSONSerialization.data(withJSONObject: event, options: [.sortedKeys])
      data.append(10)
      try events?.write(contentsOf: data)
    } catch { report("Training event failed: \(error.localizedDescription)") }
  }

  func flush(completion: (() -> Void)? = nil) {
    queue.async { [self] in
      recordEventLoss()
      do { try events?.synchronize() }
      catch { report("Training event flush failed: \(error.localizedDescription)") }
      completion?()
    }
  }

  private func directory(_ id: Double) -> URL {
    sessionDirectory.appendingPathComponent("dart-\(Int(id))")
  }

  func captureReference(_ frame: DartFrameBuffer, anchors: [CalibrationPoint],
                        encode: @escaping (DartFrameBuffer) throws -> Data) {
    let name = "reference-\(UUID().uuidString)"
    queue.async { [self] in reference = name }
    recordEvent("reference", fields: ["path": "\(name)/empty.png",
      "anchors": anchors.map { [$0.normX, $0.normY] }, "width": frame.width, "height": frame.height])
    write(to: sessionDirectory.appendingPathComponent(name)) { ["empty.png": try encode(frame)] }
  }

  func capture(_ example: DartTrainingExample, camera: String, settings: [String: Double] = [:],
               encode: @escaping (DartFrameBuffer) throws -> Data) {
    recordEvent("dart_detected", fields: ["id": example.marker.hit.id,
      "captureHostTime": example.frameHostTime,
      "prediction": example.marker.hit.label, "confidence": example.marker.hit.confidence,
      "tipNorm": [example.marker.tipNormX, example.marker.tipNormY],
      "tailNorm": [example.marker.tailNormX, example.marker.tailNormY],
      "boardMm": [example.marker.hit.xMm, example.marker.hit.yMm],
      "diffPixels": example.marker.hit.diffPixels,
      "posePixels": example.marker.pose?.points.map { [$0.x, $0.y] } ?? [],
      "settings": settings, "path": "dart-\(Int(example.marker.hit.id))"])
    write(to: directory(example.marker.hit.id)) {
      var files = try example.files(session: self.session, camera: camera, settings: settings, encode: encode)
      if let data = files["throw.labels.json"],
        var metadata = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
        metadata["reference"] = self.reference
        metadata["observedHostTime"] = example.samples.last?.time
        files["throw.labels.json"] = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
      }
      return files
    }
  }

  func capture(_ diagnostic: DartTrainingDiagnostic, camera: String,
               encode: @escaping (DartFrameBuffer) throws -> Data) {
    let name = "issue-\(UUID().uuidString)"
    recordEvent("reference_recapture", fields: ["state": diagnostic.state, "path": name,
      "captureHostTime": diagnostic.frameHostTime])
    write(to: sessionDirectory.appendingPathComponent(name)) {
      try diagnostic.files(session: self.session, camera: camera, encode: encode)
    }
  }

  private func write(to folder: URL, files: @escaping () throws -> [String: Data]) {
    guard slots.wait(timeout: .now()) == .success else {
      recordEvent("artifact_skipped", fields: ["path": folder.lastPathComponent, "reason": "image_queue_busy"])
      return
    }
    queue.async { [self] in
      defer { slots.signal() }
      do {
        guard hasRecordingSpace() else {
          appendEvent("artifact_skipped", fields: ["path": folder.lastPathComponent, "reason": "low_disk_space"])
          report("Training images paused: less than 2 GB free. Existing recordings are kept.")
          return
        }
        let output = try files()
        guard hasRecordingSpace(for: output.values.reduce(Int64(0), { $0 + Int64($1.count) })) else {
          appendEvent("artifact_skipped", fields: ["path": folder.lastPathComponent, "reason": "low_disk_space"])
          return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in output {
          try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
        appendEvent("artifact_saved", fields: ["path": folder.lastPathComponent, "files": output.keys.sorted()])
      } catch {
        appendEvent("artifact_failed", fields: ["path": folder.lastPathComponent, "error": error.localizedDescription])
        report("Training capture failed: \(error.localizedDescription)")
      }
    }
  }

  func correct(id: Double, label: String, completion: (() -> Void)? = nil) {
    guard id.isFinite, id > 0, id < Double(Int.max) else { return }
    recordEvent("score_corrected", fields: ["id": id, "label": label])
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
