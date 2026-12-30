internal import AVFoundation
internal import CoreMedia
internal import CoreVideo
internal import Foundation
internal import Dispatch

/// Records the untouched sensor feed, including periods when vision is paused,
/// uncalibrated or rejecting changes. Encoding never runs on the vision queue.
/// Only three camera-owned sample buffers may wait for this queue at a time.
internal final class DartSessionRecorder {
  private final class Segment {
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let id: String
    let start: Double
    let camera: String
    let width, height: Int
    var frames = 0
    var end: Double

    init(writer: AVAssetWriter, input: AVAssetWriterInput, id: String,
         start: Double, camera: String, width: Int, height: Int) {
      self.writer = writer; self.input = input; self.id = id
      self.start = start; self.end = start; self.camera = camera
      self.width = width; self.height = height
    }
  }

  private let store: DartTrainingStore
  private let report: (String) -> Void
  private let queue = DispatchQueue(label: "com.nitrodarts.training.video", qos: .utility)
  private let slots = DispatchSemaphore(value: 3)
  private var segment: Segment?
  private var stopped = false
  private var finishing = 0
  private var nextAttempt: Double = 0
  private var lastSpaceCheck: Double = -.infinity
  private var reportedLowSpace = false

  init(store: DartTrainingStore, report: @escaping (String) -> Void) {
    self.store = store; self.report = report
  }

  func append(_ buffer: CMSampleBuffer, hostTime: Double, camera: String) {
    let pts = CMSampleBufferGetPresentationTimeStamp(buffer)
    guard pts.isValid, !pts.isIndefinite, pts.seconds.isFinite else { return }
    guard slots.wait(timeout: .now()) == .success else {
      store.recordEvent("video_frame_dropped", fields: ["sourceTime": pts.seconds,
        "captureHostTime": hostTime, "reason": "encoder_queue_busy"])
      return
    }
    queue.async { [self] in
      defer { slots.signal() }
      guard !stopped, hostTime >= nextAttempt,
        let pixels = CMSampleBufferGetImageBuffer(buffer) else { return }
      if hostTime - lastSpaceCheck >= 2 {
        lastSpaceCheck = hostTime
        guard store.hasRecordingSpace() else {
          finish(reason: "low_disk_space")
          nextAttempt = hostTime + 5
          store.recordEvent("video_paused", fields: ["reason": "low_disk_space"])
          if !reportedLowSpace {
            reportedLowSpace = true
            report("Training recording paused: less than 2 GB free. Existing recordings are kept.")
          }
          return
        }
        reportedLowSpace = false
      }
      let width = CVPixelBufferGetWidth(pixels), height = CVPixelBufferGetHeight(pixels)
      if let current = segment,
        pts.seconds - current.start >= 60 || pts.seconds <= current.end && current.frames > 0
          || current.width != width || current.height != height || current.camera != camera
      {
        finish(reason: "segment_boundary")
      }
      do {
        if segment == nil {
          // Bound finalizers too, even if a slow disk takes longer than a minute.
          guard finishing < 2 else {
            store.recordEvent("video_frame_dropped", fields: ["sourceTime": pts.seconds,
              "reason": "previous_segments_finishing"])
            return
          }
          segment = try start(at: pts, hostTime: hostTime, camera: camera, width: width, height: height)
        }
        guard let current = segment else { return }
        guard current.writer.status == .writing else {
          throw current.writer.error ?? CocoaError(.fileWriteUnknown)
        }
        guard current.input.isReadyForMoreMediaData else {
          store.recordEvent("video_frame_dropped", fields: ["sourceTime": pts.seconds,
            "captureHostTime": hostTime, "reason": "encoder_backpressure", "segment": current.id])
          return
        }
        guard current.input.append(buffer) else {
          throw current.writer.error ?? CocoaError(.fileWriteUnknown)
        }
        store.recordEvent("video_frame", fields: ["segment": current.id, "index": current.frames,
          "sourceTime": pts.seconds, "captureHostTime": hostTime])
        current.frames += 1
        current.end = pts.seconds
      } catch {
        store.recordEvent("video_error", fields: ["sourceTime": pts.seconds, "error": error.localizedDescription])
        report("Training video failed: \(error.localizedDescription)")
        finish(reason: "writer_error")
        nextAttempt = hostTime + 5
      }
    }
  }

  func stop(reason: String) {
    queue.async { [self] in
      stopped = true
      finish(reason: reason)
      store.recordEvent("video_stopped", fields: ["reason": reason])
      store.flush()
    }
  }

  private func start(at time: CMTime, hostTime: Double, camera: String,
                     width: Int, height: Int) throws -> Segment {
    let folder = store.sessionDirectory.appendingPathComponent("video")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let id = UUID().uuidString
    let url = folder.appendingPathComponent("\(id).partial.mp4")
    let writer = try AVAssetWriter(url: url, fileType: .mp4)
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width, AVVideoHeightKey: height,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: max(8_000_000, width * height * 10),
        AVVideoMaxKeyFrameIntervalDurationKey: 1,
        AVVideoAllowFrameReorderingKey: false
      ]
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = true
    guard writer.canAdd(input) else { throw CocoaError(.fileWriteUnknown) }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: time)
    store.recordEvent("video_segment_started", fields: ["segment": id,
      "path": "video/\(id).mp4", "partialPath": "video/\(id).partial.mp4",
      "sourceTime": time.seconds, "captureHostTime": hostTime, "cameraId": camera,
      "width": width, "height": height, "codec": "h264", "audio": false])
    return Segment(writer: writer, input: input, id: id, start: time.seconds,
      camera: camera, width: width, height: height)
  }

  private func finish(reason: String) {
    guard let current = segment else { return }
    segment = nil
    guard current.writer.status == .writing, current.frames > 0 else {
      // Cancellation may remove the partial file. Keep anything that already
      // accepted frames for diagnosis/recovery instead of deleting evidence.
      if current.frames == 0 { current.writer.cancelWriting() }
      store.recordEvent("video_segment_incomplete", fields: ["segment": current.id,
        "reason": reason, "frames": current.frames])
      return
    }
    finishing += 1
    current.input.markAsFinished()
    current.writer.finishWriting { [self] in
      queue.async { [self] in
        finishing -= 1
        do {
          guard current.writer.status == .completed else {
            throw current.writer.error ?? CocoaError(.fileWriteUnknown)
          }
          let folder = store.sessionDirectory.appendingPathComponent("video")
          try FileManager.default.moveItem(at: folder.appendingPathComponent("\(current.id).partial.mp4"),
            to: folder.appendingPathComponent("\(current.id).mp4"))
          store.recordEvent("video_segment_completed", fields: ["segment": current.id,
            "path": "video/\(current.id).mp4", "frames": current.frames,
            "cameraId": current.camera, "width": current.width, "height": current.height,
            "firstSourceTime": current.start, "lastSourceTime": current.end, "reason": reason])
        } catch {
          store.recordEvent("video_segment_incomplete", fields: ["segment": current.id,
            "reason": reason, "frames": current.frames, "error": error.localizedDescription])
          report("Training video finalization failed: \(error.localizedDescription)")
        }
        store.flush()
      }
    }
  }
}
