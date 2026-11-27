import AVFoundation
import UIKit
import Combine

/// Runs the tests and keeps their results for the report.
@MainActor
final class TestRunner: ObservableObject {
  static let shared = TestRunner()

  struct Sweep: Codable, Identifiable {
    var id = UUID()
    var pose: String
    var startedAt: Date
    var setups: [CaptureLab.SetupResult] = []
    var lensChecks: [LensCheck] = []
    var clips: [ClipReport] = []
  }

  struct LensCheck: Codable {
    var camera: String
    var lens: String
    var result: String
  }

  /// Per camera: did the system offer the outer display accessory while it ran?
  struct OuterCameraCheck: Codable, Identifiable {
    var id = UUID()
    var camera: String
    var pose: String
    var running: Bool
    var accessoryAvailable: Bool
    var contentVisible: Bool
    var contentSize: String
    var framesPerSecond: Double
    var systemSaysBackwardFacing: Bool
    var waitedSeconds: Double
  }

  @Published var inventories: [CameraInventory] = []
  @Published var sweeps: [Sweep] = []
  @Published var outerChecks: [OuterCameraCheck] = []
  @Published var outerRecordings: [ClipReport] = []
  @Published var manualClips: [ClipReport] = []
  @Published var answers: [String: String] = [:]
  @Published var notes = ""
  @Published var status = ""
  @Published var isBusy = false
  @Published var permissions: [String: String] = [:]

  var latestInventory: CameraInventory? { inventories.last }

  // MARK: Permissions

  func requestPermissions() async {
    let camera = await AVCaptureDevice.requestAccess(for: .video)
    let microphone = await AVCaptureDevice.requestAccess(for: .audio)
    permissions = ["camera": "\(camera)", "microphone": "\(microphone)"]
    logEvent("app", "permissions", permissions)
  }

  // MARK: 1. Cameras

  func scanCameras() {
    let inventory = CameraInventory.take()
    inventories.append(inventory)
    status = "Found \(inventory.cameras.count) cameras; Teleprompter lists \(inventory.teleprompterCameraIDs.count)."
  }

  // MARK: 2. Sweep

  /// Every camera, every Teleprompter lens button, a 2 s clip at each, plus one clip per camera
  /// oriented by the rotation coordinator to compare with Teleprompter's orientation.
  func runSweep() async {
    guard !isBusy else { return }
    isBusy = true
    defer { isBusy = false }
    await requestPermissions()
    scanCameras()

    var sweep = Sweep(pose: DeviceState.shared.poseLabel, startedAt: Date())
    logEvent("sweep", "sweep started", ["pose": sweep.pose])
    let cameras = CameraInventory.discoverAll()
    for (index, camera) in cameras.enumerated() {
      status = "Camera \(index + 1) of \(cameras.count): \(camera.localizedName)"
      let setup = await CaptureLab.shared.setUp(camera)
      sweep.setups.append(setup)
      guard setup.isRunning else {
        continue
      }
      // let exposure settle before the first frame we keep
      await waitUntilStable()

      let lenses = TeleprompterLenses.lenses(device: camera, format: camera.activeFormat)
      for lens in lenses {
        status = "\(camera.localizedName): lens \(String(format: "%.2g", lens.displayFactor))x"
        let result = await CaptureLab.shared.zoom(to: lens)
        sweep.lensChecks.append(LensCheck(camera: camera.label, lens: lens.label, result: result))
        let clip = await CaptureLab.shared.record(seconds: 2, strategy: .teleprompter,
                                                  label: "sweep \(String(format: "%.2g", lens.displayFactor))x")
        sweep.clips.append(clip)
      }
      if let oneX = lenses.first(where: { abs($0.displayFactor - 1) < 0.05 }) ?? lenses.first {
        _ = await CaptureLab.shared.zoom(to: oneX)
      }
      status = "\(camera.localizedName): orientation comparison"
      let clip = await CaptureLab.shared.record(seconds: 2, strategy: .rotationCoordinator, label: "sweep rotationCoordinator 1x")
      sweep.clips.append(clip)
      sweeps.removeAll { $0.id == sweep.id }
      sweeps.append(sweep)
    }
    sweeps.removeAll { $0.id == sweep.id }
    sweeps.append(sweep)
    logEvent("sweep", "sweep finished", ["clips": "\(sweep.clips.count)", "failed": "\(sweep.clips.filter { !$0.ok }.count)"])
    status = "Sweep done: \(sweep.clips.filter(\.ok).count) of \(sweep.clips.count) clips recorded."
    await setUpTeleprompterDefaultBackCamera()
  }

  /// Waits for focus and exposure to settle, up to a second and a half.
  private func waitUntilStable() async {
    guard let device = CaptureLab.shared.currentCamera else { return }
    let deadline = Date().addingTimeInterval(1.5)
    while Date() < deadline, device.isAdjustingExposure || device.isAdjustingFocus || device.isAdjustingWhiteBalance {
      try? await Task.sleep(for: .milliseconds(50))
    }
  }

  func setUpTeleprompterDefaultBackCamera() async {
    let teleprompter = CameraInventory.teleprompterCameras()
    if let back = teleprompter.first(where: { $0.position == .back }) ?? teleprompter.first {
      _ = await CaptureLab.shared.setUp(back)
    }
  }

  // MARK: 3. Outer display

  /// Runs each camera and waits for the system to offer (or not) the outer display accessory.
  func checkOuterDisplayPerCamera() async {
    guard !isBusy else { return }
    isBusy = true
    defer { isBusy = false }
    await requestPermissions()
    let state = OuterDisplayState.shared
    let cameras = CameraInventory.discoverAll()
    for (index, camera) in cameras.enumerated() {
      status = "Outer display with camera \(index + 1) of \(cameras.count): \(camera.localizedName)"
      let setup = await CaptureLab.shared.setUp(camera)
      let started = Date()
      // the system decides; give it up to 4 s to offer the accessory and draw it
      while Date().timeIntervalSince(started) < 4, !(state.isAvailable && state.contentVisible) {
        try? await Task.sleep(for: .milliseconds(100))
      }
      // then a second of drawing for the frame rate
      if state.contentVisible {
        try? await Task.sleep(for: .seconds(1.2))
      }
      let check = OuterCameraCheck(camera: camera.label, pose: DeviceState.shared.poseLabel, running: setup.isRunning,
                                   accessoryAvailable: state.isAvailable, contentVisible: state.contentVisible,
                                   contentSize: state.contentSize, framesPerSecond: state.framesPerSecond,
                                   systemSaysBackwardFacing: state.backwardFacing.contains { $0.hasSuffix(camera.uniqueID) },
                                   waitedSeconds: Date().timeIntervalSince(started))
      outerChecks.append(check)
      logEvent("outer", "camera check", ["camera": camera.label, "available": "\(check.accessoryAvailable)",
                                    "visible": "\(check.contentVisible)", "fps": String(format: "%.0f", check.framesPerSecond)])
    }
    status = "Outer display checked with \(cameras.count) cameras."
    await setUpTeleprompterDefaultBackCamera()
  }

  func recordWhileOuterDisplayShows() async {
    guard !isBusy else { return }
    isBusy = true
    defer { isBusy = false }
    let before = OuterDisplayState.shared.report
    status = "Recording 6 s; watch the outer display."
    let clip = await CaptureLab.shared.record(seconds: 6, strategy: .teleprompter, label: "outer display recording")
    let after = OuterDisplayState.shared.report
    logEvent("outer", "recording with accessory", ["visibleBefore": "\(before.contentVisible)", "visibleAfter": "\(after.contentVisible)",
                                              "fpsAfter": String(format: "%.0f", after.framesPerSecond)])
    outerRecordings.append(clip)
    status = clip.ok ? "Recorded \(String(format: "%.1f", clip.durationSeconds ?? 0)) s." : "Recording failed: \(clip.error ?? "?")"
  }

  func recordManual(seconds: Double) async {
    guard !isBusy else { return }
    isBusy = true
    defer { isBusy = false }
    status = "Recording \(Int(seconds)) s"
    let clip = await CaptureLab.shared.record(seconds: seconds, strategy: .teleprompter, label: "manual")
    manualClips.append(clip)
    status = clip.ok ? "Recorded \(String(format: "%.1f", clip.durationSeconds ?? 0)) s." : "Recording failed: \(clip.error ?? "?")"
  }

  func answer(_ question: String, _ value: String) {
    answers[question] = value
    logEvent("answer", question, ["answer": value, "pose": DeviceState.shared.poseLabel,
                             "camera": CaptureLab.shared.currentCamera?.label ?? "-",
                             "accessoryAvailable": "\(OuterDisplayState.shared.isAvailable)",
                             "accessoryVisible": "\(OuterDisplayState.shared.contentVisible)"])
  }

  // MARK: Report

  struct Report: Codable {
    var tool = "Duo Lab"
    var generatedAt = Date()
    var device: [String: String]
    var permissions: [String: String]
    var scenes: [DeviceState.SceneInfo]
    var inventories: [CameraInventory]
    var sweeps: [Sweep]
    var outerDisplay: OuterDisplayState.Report
    var outerCameraChecks: [OuterCameraCheck]
    var outerRecordings: [ClipReport]
    var manualClips: [ClipReport]
    var answers: [String: String]
    var notes: String
    var log: [EventLog.Entry]
  }

  func exportReport() throws -> URL {
    if inventories.isEmpty {
      scanCameras()
    }
    DeviceState.shared.refreshScenes()
    let report = Report(device: DeviceState.shared.snapshot(),
                        permissions: permissions,
                        scenes: DeviceState.shared.scenes,
                        inventories: inventories,
                        sweeps: sweeps,
                        outerDisplay: OuterDisplayState.shared.report,
                        outerCameraChecks: outerChecks,
                        outerRecordings: outerRecordings,
                        manualClips: manualClips,
                        answers: answers,
                        notes: notes,
                        log: EventLog.shared.snapshot)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(report)
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    let name = "DuoLab-\(DeviceState.modelIdentifier.replacingOccurrences(of: " ", with: ""))-\(formatter.string(from: Date())).json"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    try data.write(to: url)
    // a copy in Documents too, reachable from the Files app
    if let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      try? data.write(to: documents.appendingPathComponent(name))
    }
    logEvent("app", "report exported", ["file": name, "bytes": "\(data.count)"])
    return url
  }
}
