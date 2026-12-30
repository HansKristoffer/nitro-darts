internal import Foundation
internal import Dispatch

#if !LEGACY
func runTrainingStoreChecks(example: DartTrainingExample) {
  func require(_ value: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    guard value() else { print("FAIL training collection at line \(line): \(message)"); exit(1) }
  }
  func flush(_ store: DartTrainingStore) {
    let done = DispatchSemaphore(value: 0)
    store.flush { done.signal() }
    require(done.wait(timeout: .now() + 10) == .success, "Writer did not drain")
  }
  func events(_ store: DartTrainingStore) -> [[String: Any]] {
    let data = try! Data(contentsOf: store.sessionDirectory.appendingPathComponent("events.ndjson"))
    return data.split(separator: 10).map {
      try! JSONSerialization.jsonObject(with: Data($0)) as! [String: Any]
    }
  }
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  try! FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  // A sparse previous recording exceeds the old total-folder cap without
  // consuming 600 MiB. The collector must retain it and keep accepting data.
  let archive = root.appendingPathComponent("old-recording")
  require(FileManager.default.createFile(atPath: archive.path, contents: nil), "Create sparse recording")
  let handle = try! FileHandle(forWritingTo: archive)
  try! handle.truncate(atOffset: 600 * 1024 * 1024)
  try! handle.close()
  let model = root.appendingPathComponent("BrioPose.json")
  try! Data("exact model snapshot".utf8).write(to: model)
  let store = DartTrainingStore(root: root, availableBytes: { _ in 4 * 1024 * 1024 * 1024 }) { fatalError($0) }
  store.begin(metadata: ["cameraName": "test camera", "appBuild": "test"], resources: [model])
  store.captureReference(example.before, anchors: example.anchors) { Data($0.rgb.prefix(12)) }
  store.capture(example, camera: "test camera", settings: ["sourceTime": 12.5]) { Data($0.rgb.prefix(12)) }
  store.correct(id: example.marker.hit.id, label: "BULL")
  // Preserve corrections even if an image was never written.
  store.correct(id: 9999, label: "T20")
  store.recordEvent("video_frame", fields: ["segment": "test", "index": 0,
    "sourceTime": 12.5, "captureHostTime": 100.5])
  flush(store)
  let metadata = try! JSONSerialization.jsonObject(with: Data(contentsOf:
    store.sessionDirectory.appendingPathComponent("dart-\(Int(example.marker.hit.id))/throw.labels.json"))) as! [String: Any]
  require(metadata["prediction"] as? String == example.marker.hit.label, "Prediction was overwritten")
  require(metadata["correctedScore"] as? String == "BULL", "Correction was lost")
  require(metadata["reviewed"] as? Bool == false, "A score edit approved landmarks")
  require(metadata["reference"] as? String != nil, "Missing paired reference")
  let reference = metadata["reference"] as! String
  require(FileManager.default.fileExists(atPath: store.sessionDirectory.appendingPathComponent("\(reference)/empty.png").path),
    "Reference pixels were not retained")
  require((try! Data(contentsOf: store.sessionDirectory.appendingPathComponent("Models/BrioPose.json")))
    == Data("exact model snapshot".utf8), "Wrong model provenance")
  let timeline = events(store)
  require(timeline.contains { $0["kind"] as? String == "score_corrected" && $0["id"] as? Double == 9999 },
    "Correction without PNG was discarded")
  require(timeline.contains { $0["kind"] as? String == "video_frame" && $0["sourceTime"] as? Double == 12.5 },
    "Media clock was lost")
  require(FileManager.default.fileExists(atPath: archive.path), "Old recording was deleted")

  var encoded = false
  var notices: [String] = []
  let full = DartTrainingStore(root: root.appendingPathComponent("low-space"),
    availableBytes: { _ in 1024 * 1024 * 1024 }) { notices.append($0) }
  full.capture(example, camera: "test") { _ in encoded = true; return Data() }
  full.correct(id: 10, label: "MISS")
  flush(full)
  require(!encoded, "Expensive PNG work ran after storage was exhausted")
  require(!notices.isEmpty, "Low-space stop was silent")
  let lowEvents = events(full)
  require(lowEvents.contains { $0["kind"] as? String == "artifact_skipped" && $0["reason"] as? String == "low_disk_space" },
    "Low-space gap was not recorded")
  require(lowEvents.contains { $0["kind"] as? String == "score_corrected" }, "Low space discarded correction metadata")

  let busy = DartTrainingStore(root: root.appendingPathComponent("busy"),
    availableBytes: { _ in 4 * 1024 * 1024 * 1024 }) { fatalError($0) }
  let entered = DispatchSemaphore(value: 0), release = DispatchSemaphore(value: 0)
  var first = true
  busy.capture(example, camera: "test") { _ in
    if first {
      first = false; entered.signal()
      require(release.wait(timeout: .now() + 5) == .success, "Blocked writer timeout")
    }
    return Data([1])
  }
  require(entered.wait(timeout: .now() + 5) == .success, "Writer did not start")
  busy.capture(example, camera: "test") { _ in Data([2]) }
  busy.capture(example, camera: "test") { _ in Data([3]) }
  release.signal()
  flush(busy)
  let busyEvents = events(busy)
  require(busyEvents.filter { $0["kind"] as? String == "dart_detected" }.count == 3,
    "Queue pressure erased detection events")
  require(busyEvents.contains { $0["kind"] as? String == "artifact_skipped" && $0["reason"] as? String == "image_queue_busy" },
    "Queue gap was not recorded")

  let blocked = DartTrainingStore(root: root.appendingPathComponent("metadata-pressure"),
    availableBytes: { _ in 4 * 1024 * 1024 * 1024 }) { fatalError($0) }
  let blockedWriter = DispatchSemaphore(value: 0), unblock = DispatchSemaphore(value: 0)
  var encodedFirst = false
  blocked.capture(example, camera: "test") { _ in
    if !encodedFirst {
      encodedFirst = true; blockedWriter.signal()
      require(unblock.wait(timeout: .now() + 5) == .success, "Metadata pressure timeout")
    }
    return Data([1])
  }
  require(blockedWriter.wait(timeout: .now() + 5) == .success, "Pressure writer did not start")
  for index in 0..<900 { blocked.recordEvent("pressure", fields: ["index": index]) }
  unblock.signal()
  flush(blocked)
  let pressured = events(blocked)
  let kept = pressured.filter { $0["kind"] as? String == "pressure" }.count
  let lost = pressured.filter { $0["kind"] as? String == "events_dropped" }
    .reduce(0) { $0 + ($1["count"] as? Int ?? 0) }
  require(kept <= 512 && lost > 0 && kept + lost == 900, "Metadata buffering was unbounded or silently lost events")
  print("Session provenance, retained references, >512 MiB collection, corrections, low-space and queue-pressure checks passed")
}
#endif
