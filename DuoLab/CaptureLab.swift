@preconcurrency import AVFoundation
import UIKit
import Combine

/// A capture session set up the way TeleprompterX's CaptureSession sets one up (1080p preset,
/// 30 fps, camera + microphone into an AVCaptureMovieFileOutput, orientation from the interface),
/// with every step timed and every error and notification logged.
final class CaptureLab: NSObject, ObservableObject {
  static let shared = CaptureLab()

  let session = AVCaptureSession()
  private let movieOutput = AVCaptureMovieFileOutput()
  private let queue = DispatchQueue(label: "io.fadel.DuoLab.capture")

  @Published private(set) var currentCamera: AVCaptureDevice?
  @Published private(set) var isRunning = false
  @Published private(set) var isRecording = false
  @Published private(set) var lenses: [TeleprompterLenses.Lens] = []
  @Published private(set) var zoomDisplay: Double = 1
  @Published private(set) var activeConstituent: String = "-"
  @Published private(set) var lastError: String?

  private var videoInput: AVCaptureDeviceInput?
  private var audioInput: AVCaptureDeviceInput?
  private var observations: [NSKeyValueObservation] = []
  private var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
  private var subscriptions = Set<AnyCancellable>()
  private var recordingContinuation: CheckedContinuation<(URL, Error?), Never>?
  weak var previewLayer: AVCaptureVideoPreviewLayer?

  override init() {
    super.init()
    let center = NotificationCenter.default
    let events: [(Notification.Name, String)] = [
      (AVCaptureSession.runtimeErrorNotification, "session runtime error"),
      (AVCaptureSession.didStartRunningNotification, "session did start running"),
      (AVCaptureSession.didStopRunningNotification, "session did stop running"),
      (AVCaptureSession.wasInterruptedNotification, "session was interrupted"),
      (AVCaptureSession.interruptionEndedNotification, "session interruption ended"),
      (AVCaptureDevice.wasConnectedNotification, "device connected"),
      (AVCaptureDevice.wasDisconnectedNotification, "device disconnected"),
      (AVCaptureDevice.subjectAreaDidChangeNotification, "subject area changed"),
    ]
    for (name, message) in events where name != AVCaptureDevice.subjectAreaDidChangeNotification {
      center.publisher(for: name)
        .sink { [weak self] note in
          var data: [String: String] = [:]
          if let error = note.userInfo?[AVCaptureSessionErrorKey] as? NSError {
            data["error"] = "\(error.domain) \(error.code): \(error.localizedDescription)"
            data["userInfo"] = "\(error.userInfo)"
            DispatchQueue.main.async { self?.lastError = data["error"] }
          }
          if let reason = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int {
            data["reason"] = AVCaptureSession.InterruptionReason(rawValue: reason)?.name ?? "\(reason)"
          }
          if let device = note.object as? AVCaptureDevice {
            data["device"] = device.label
          }
          logEvent("session", message, data)
          DispatchQueue.main.async { self?.isRunning = self?.session.isRunning ?? false }
        }
        .store(in: &subscriptions)
    }
  }

  // MARK: Setup

  struct SetupResult: Codable {
    var camera: String
    var ok: Bool
    var error: String?
    var preset: String
    var activeFormat: String?
    var frameRate: Double?
    var configureMs: Double
    var startRunningMs: Double?
    var isRunning: Bool
    var lenses: [String]
    var switchOverFactors: [Double]
    var minZoom: Double?
    var maxZoom: Double?
    var displayZoomMultiplier: Double?
    var rotation: RotationInfo?
  }

  struct RotationInfo: Codable {
    var interfaceOrientation: String
    var deviceOrientation: String
    /// What Teleprompter puts on the movie output: the preview connection's orientation, which
    /// follows the interface orientation.
    var teleprompterVideoOrientation: String
    var teleprompterAngle: Double
    var coordinatorCaptureAngle: Double?
    var coordinatorPreviewAngle: Double?
    /// iOS 27: the camera's angle for each device orientation (cameras on a foldable may be
    /// mounted differently).
    var anglesRelativeToOrientation: [String: Double]?
  }

  /// Puts `device` in the session, as Teleprompter does, and starts it.
  func setUp(_ device: AVCaptureDevice, withAudio: Bool = true) async -> SetupResult {
    await withCheckedContinuation { continuation in
      queue.async {
        continuation.resume(returning: self.setUpOnQueue(device, withAudio: withAudio))
      }
    }
  }

  private func setUpOnQueue(_ device: AVCaptureDevice, withAudio: Bool) -> SetupResult {
    let started = CACurrentMediaTime()
    logEvent("setup", "setting up camera", ["camera": device.label])
    var errorText: String?

    session.beginConfiguration()
    if let videoInput {
      session.removeInput(videoInput)
      self.videoInput = nil
    }
    if session.canSetSessionPreset(.hd1920x1080) {
      session.sessionPreset = .hd1920x1080
    } else {
      session.sessionPreset = .high
    }
    do {
      let input = try AVCaptureDeviceInput(device: device)
      if session.canAddInput(input) {
        session.addInput(input)
        videoInput = input
        if !device.supportsSessionPreset(session.sessionPreset) {
          session.sessionPreset = .high
        }
      } else {
        errorText = "canAddInput returned false"
      }
    } catch {
      let nsError = error as NSError
      errorText = "AVCaptureDeviceInput failed: \(nsError.domain) \(nsError.code) \(nsError.localizedDescription)"
    }

    if withAudio, audioInput == nil, let microphone = AVCaptureDevice.default(for: .audio) {
      do {
        let input = try AVCaptureDeviceInput(device: microphone)
        if session.canAddInput(input) {
          session.addInput(input)
          audioInput = input
        } else {
          logEvent("setup", "can't add microphone input")
        }
      } catch {
        logEvent("setup", "microphone input failed", ["error": "\(error)"])
      }
    }

    if !session.outputs.contains(movieOutput) {
      if session.canAddOutput(movieOutput) {
        session.addOutput(movieOutput)
      } else {
        errorText = (errorText.map { $0 + "; " } ?? "") + "canAddOutput(movie) returned false"
      }
    }
    session.commitConfiguration()

    // 30 fps at the preset's resolution, as Teleprompter's applyPreferredFrameRate does
    var frameRate: Double?
    if videoInput != nil {
      let dimensions = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
      if let format = TeleprompterLenses.format(on: device, width: dimensions.width, height: dimensions.height, frameRate: 30) {
        do {
          try device.lockForConfiguration()
          if device.activeFormat != format {
            device.activeFormat = format
          }
          device.activeVideoMinFrameDuration = CMTime(value: 1, timescale: 30)
          device.activeVideoMaxFrameDuration = CMTime(value: 1, timescale: 30)
          // 1x, the main lens, as the Camera app opens: a virtual device starts on its widest lens
          let oneX = 1 / device.displayVideoZoomFactorMultiplier
          let maximum = min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor)
          device.videoZoomFactor = min(max(oneX, device.minAvailableVideoZoomFactor), maximum)
          device.unlockForConfiguration()
          frameRate = 30
        } catch {
          logEvent("setup", "lockForConfiguration failed", ["error": "\(error)"])
        }
      }
    }
    let configureMs = (CACurrentMediaTime() - started) * 1000

    var startRunningMs: Double?
    if videoInput != nil {
      let runStarted = CACurrentMediaTime()
      if !session.isRunning {
        session.startRunning()
      }
      startRunningMs = (CACurrentMediaTime() - runStarted) * 1000
    }

    let lenses = videoInput != nil ? TeleprompterLenses.lenses(device: device, format: device.activeFormat) : []
    observe(device)
    let rotation = videoInput != nil ? rotationInfo(for: device) : nil

    DispatchQueue.main.async {
      self.currentCamera = self.videoInput?.device
      self.isRunning = self.session.isRunning
      self.lenses = lenses
      self.lastError = errorText
      self.previewLayer?.session = self.session
    }

    let result = SetupResult(camera: device.label,
                             ok: errorText == nil && session.isRunning,
                             error: errorText,
                             preset: session.sessionPreset.rawValue,
                             activeFormat: videoInput != nil ? device.activeFormat.summary : nil,
                             frameRate: frameRate,
                             configureMs: configureMs,
                             startRunningMs: startRunningMs,
                             isRunning: session.isRunning,
                             lenses: lenses.map(\.label),
                             switchOverFactors: device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue),
                             minZoom: Double(device.minAvailableVideoZoomFactor),
                             maxZoom: Double(device.maxAvailableVideoZoomFactor),
                             displayZoomMultiplier: Double(device.displayVideoZoomFactorMultiplier),
                             rotation: rotation)
    logEvent("setup", result.ok ? "camera running" : "camera setup failed", [
      "camera": device.label,
      "error": errorText ?? "-",
      "isRunning": "\(session.isRunning)",
      "lenses": result.lenses.joined(separator: ", "),
      "configureMs": String(format: "%.0f", configureMs),
      "startRunningMs": startRunningMs.map { String(format: "%.0f", $0) } ?? "-",
    ])
    return result
  }

  func stop() {
    queue.async {
      if self.session.isRunning {
        self.session.stopRunning()
      }
      DispatchQueue.main.async { self.isRunning = false }
    }
  }

  // MARK: Observing the device

  private func observe(_ device: AVCaptureDevice) {
    observations = [
      device.observe(\.activePrimaryConstituent, options: [.initial, .new]) { [weak self] device, _ in
        let name = device.activePrimaryConstituent?.deviceType.shortName ?? "-"
        DispatchQueue.main.async { self?.activeConstituent = name }
        if device.isVirtualDevice {
          logEvent("device", "active lens", ["lens": device.activePrimaryConstituent?.label ?? "nil",
                                        "zoom": String(format: "%.2f", device.videoZoomFactor)])
        }
      },
      device.observe(\.videoZoomFactor, options: [.initial, .new]) { [weak self] device, _ in
        let display = Double(device.videoZoomFactor * device.displayVideoZoomFactorMultiplier)
        DispatchQueue.main.async { self?.zoomDisplay = display }
      },
      device.observe(\.isSuspended, options: [.new]) { device, _ in
        logEvent("device", "suspended changed", ["camera": device.label, "isSuspended": "\(device.isSuspended)"])
      },
      device.observe(\.activeFormat, options: [.new]) { device, _ in
        logEvent("device", "active format changed", ["camera": device.label, "format": device.activeFormat.summary])
      },
    ]
    DispatchQueue.main.async {
      self.rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: self.previewLayer)
    }
  }

  // MARK: Orientation

  private func rotationInfo(for device: AVCaptureDevice) -> RotationInfo {
    var info: RotationInfo!
    DispatchQueue.main.sync {
      let interface = currentInterfaceOrientation()
      let videoOrientation = AVCaptureVideoOrientation(interface) ?? .portrait
      let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: previewLayer)
      var relative: [String: Double]?
      if #available(iOS 27.0, *) {
        relative = [:]
        for orientation in [AVCaptureVideoOrientation.portrait, .portraitUpsideDown, .landscapeLeft, .landscapeRight] {
          relative?[orientation.name] = Double(coordinator.videoRotationAngleRelative(toDeviceOrientation: orientation))
        }
      }
      info = RotationInfo(interfaceOrientation: interface.name,
                          deviceOrientation: UIDevice.current.orientation.name,
                          teleprompterVideoOrientation: videoOrientation.name,
                          teleprompterAngle: videoOrientation.rotationAngle,
                          coordinatorCaptureAngle: Double(coordinator.videoRotationAngleForHorizonLevelCapture),
                          coordinatorPreviewAngle: Double(coordinator.videoRotationAngleForHorizonLevelPreview),
                          anglesRelativeToOrientation: relative)
    }
    return info
  }

  private func currentInterfaceOrientation() -> UIInterfaceOrientation {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let main = scenes.first { $0.session.role == .windowApplication } ?? scenes.first
    return main?.interfaceOrientation ?? .portrait
  }

  // MARK: Zoom

  /// Goes to a lens button's zoom the way Teleprompter does (a ramp), and waits until it's there.
  func zoom(to lens: TeleprompterLenses.Lens) async -> String {
    await withCheckedContinuation { continuation in
      queue.async {
        guard let device = self.videoInput?.device else {
          continuation.resume(returning: "no camera")
          return
        }
        do {
          try device.lockForConfiguration()
          device.ramp(toVideoZoomFactor: lens.deviceFactor, withRate: 8)
          device.unlockForConfiguration()
        } catch {
          continuation.resume(returning: "lock failed: \(error)")
          return
        }
        self.waitForZoom(device, target: lens.deviceFactor, deadline: CACurrentMediaTime() + 3) { reached in
          let text = "zoom \(String(format: "%.2f", device.videoZoomFactor)) of \(String(format: "%.2f", lens.deviceFactor)), lens \(device.activePrimaryConstituent?.deviceType.shortName ?? "-")\(reached ? "" : ", not reached in 3 s")"
          logEvent("zoom", "lens button", ["lens": lens.label, "result": text])
          continuation.resume(returning: text)
        }
      }
    }
  }

  private func waitForZoom(_ device: AVCaptureDevice, target: CGFloat, deadline: CFTimeInterval, done: @escaping (Bool) -> Void) {
    if abs(device.videoZoomFactor - target) < 0.01, !device.isRampingVideoZoom {
      done(true)
    } else if CACurrentMediaTime() > deadline {
      done(false)
    } else {
      queue.asyncAfter(deadline: .now() + 0.05) {
        self.waitForZoom(device, target: target, deadline: deadline, done: done)
      }
    }
  }

  func setZoomDisplay(_ display: Double) {
    queue.async {
      guard let device = self.videoInput?.device else { return }
      let factor = CGFloat(display) / device.displayVideoZoomFactorMultiplier
      let maximum = min(device.maxAvailableVideoZoomFactor, device.activeFormat.videoMaxZoomFactor)
      let clamped = min(max(factor, device.minAvailableVideoZoomFactor), maximum)
      do {
        try device.lockForConfiguration()
        device.cancelVideoZoomRamp()
        device.videoZoomFactor = clamped
        device.unlockForConfiguration()
      } catch {
        logEvent("zoom", "lock failed", ["error": "\(error)"])
      }
    }
  }

  // MARK: Recording

  enum OrientationStrategy: String, Codable {
    /// The preview connection's orientation, from the interface orientation (TeleprompterX).
    case teleprompter
    /// AVCaptureDevice.RotationCoordinator's horizon-level capture angle.
    case rotationCoordinator
  }

  /// Records `seconds` of video and sound, then reads the file back.
  func record(seconds: Double, strategy: OrientationStrategy, label: String) async -> ClipReport {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("clip-\(UUID().uuidString.prefix(8)).mov")
    let camera = currentCamera?.label ?? "-"
    let rotation: Double = await MainActor.run {
      switch strategy {
      case .teleprompter:
        return (AVCaptureVideoOrientation(currentInterfaceOrientation()) ?? .portrait).rotationAngle
      case .rotationCoordinator:
        return Double(rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? 90)
      }
    }
    let requested = CACurrentMediaTime()

    let (finishedURL, error): (URL, Error?) = await withCheckedContinuation { continuation in
      queue.async {
        guard self.session.isRunning, let connection = self.movieOutput.connection(with: .video) else {
          continuation.resume(returning: (url, NSError(domain: "DuoLab", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "session not running or no video connection"])))
          return
        }
        if connection.isVideoRotationAngleSupported(CGFloat(rotation)) {
          connection.videoRotationAngle = CGFloat(rotation)
        } else {
          logEvent("record", "rotation angle not supported", ["angle": "\(rotation)"])
        }
        if connection.isVideoMirroringSupported {
          connection.automaticallyAdjustsVideoMirroring = false
          connection.isVideoMirrored = false
        }
        self.recordingContinuation = continuation
        self.movieOutput.startRecording(to: url, recordingDelegate: self)
        DispatchQueue.main.async { self.isRecording = true }
        self.queue.asyncAfter(deadline: .now() + seconds) {
          if self.movieOutput.isRecording {
            self.movieOutput.stopRecording()
          }
        }
      }
    }
    let elapsed = CACurrentMediaTime() - requested
    let report = await ClipReport.read(url: finishedURL, error: error, label: label, camera: camera,
                                       strategy: strategy, rotationAngle: rotation, wallSeconds: elapsed)
    try? FileManager.default.removeItem(at: finishedURL)
    logEvent("record", report.ok ? "clip recorded" : "clip failed", [
      "label": label, "camera": camera, "strategy": strategy.rawValue,
      "duration": String(format: "%.2f", report.durationSeconds ?? -1),
      "size": report.naturalSize ?? "-", "transform": report.transform ?? "-",
      "error": report.error ?? "-",
    ])
    return report
  }
}

extension CaptureLab: AVCaptureFileOutputRecordingDelegate {
  func fileOutput(_ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL, from connections: [AVCaptureConnection]) {
    logEvent("record", "did start recording", ["connections": connections.map { $0.inputPorts.map(\.mediaType.rawValue).joined(separator: "+") }.joined(separator: ", ")])
  }

  func fileOutput(_ output: AVCaptureFileOutput, didFinishRecordingTo outputFileURL: URL,
                  from connections: [AVCaptureConnection], error: Error?) {
    // AVFoundation reports some successful recordings with an error carrying "finished successfully"
    var reportedError = error
    if let nsError = error as NSError?,
       (nsError.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool) == true {
      reportedError = nil
    }
    DispatchQueue.main.async { self.isRecording = false }
    recordingContinuation?.resume(returning: (outputFileURL, reportedError))
    recordingContinuation = nil
  }
}

// MARK: Reading a clip back

struct ClipReport: Codable, Identifiable {
  var id = UUID()
  var label: String
  var camera: String
  var strategy: CaptureLab.OrientationStrategy
  var rotationAngle: Double
  var pose: String
  var ok: Bool
  var error: String?
  var wallSeconds: Double
  var durationSeconds: Double?
  var fileBytes: Int?
  var videoTracks: Int?
  var audioTracks: Int?
  var naturalSize: String?
  var transform: String?
  var nominalFrameRate: Double?
  var codec: String?
  /// A small JPEG of the middle frame, as the clip plays (transform applied): shows whether the
  /// picture is upright, which lens it came from and whether it's black.
  var thumbnailJPEGBase64: String?
  var averageLuma: Double?

  static func read(url: URL, error: Error?, label: String, camera: String,
                   strategy: CaptureLab.OrientationStrategy, rotationAngle: Double, wallSeconds: Double) async -> ClipReport {
    let pose = await MainActor.run { DeviceState.shared.poseLabel }
    var report = ClipReport(label: label, camera: camera, strategy: strategy, rotationAngle: rotationAngle, pose: pose,
                            ok: false, error: error.map { e in
                              let nsError = e as NSError
                              return "\(nsError.domain) \(nsError.code): \(nsError.localizedDescription) \(nsError.userInfo)"
                            }, wallSeconds: wallSeconds)
    guard FileManager.default.fileExists(atPath: url.path) else {
      report.error = report.error ?? "no file written"
      return report
    }
    report.fileBytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? nil
    let asset = AVURLAsset(url: url)
    do {
      let duration = try await asset.load(.duration)
      report.durationSeconds = duration.seconds
      let videoTracks = try await asset.loadTracks(withMediaType: .video)
      let audioTracks = try await asset.loadTracks(withMediaType: .audio)
      report.videoTracks = videoTracks.count
      report.audioTracks = audioTracks.count
      if let track = videoTracks.first {
        let (size, transform, frameRate, descriptions) = try await track.load(.naturalSize, .preferredTransform,
                                                                              .nominalFrameRate, .formatDescriptions)
        report.naturalSize = "\(Int(size.width))x\(Int(size.height))"
        report.transform = "a=\(transform.a) b=\(transform.b) c=\(transform.c) d=\(transform.d) (\(Int((atan2(transform.b, transform.a) * 180 / .pi).rounded()))°)"
        report.nominalFrameRate = Double(frameRate)
        if let description = descriptions.first {
          let code = CMFormatDescriptionGetMediaSubType(description)
          report.codec = String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .ascii)
        }
      }
      let generator = AVAssetImageGenerator(asset: asset)
      generator.appliesPreferredTrackTransform = true
      generator.maximumSize = CGSize(width: 320, height: 320)
      let middle = CMTime(seconds: max(0, duration.seconds / 2), preferredTimescale: 600)
      let (image, _) = try await generator.image(at: middle)
      let uiImage = UIImage(cgImage: image)
      report.thumbnailJPEGBase64 = uiImage.jpegData(compressionQuality: 0.6)?.base64EncodedString()
      report.averageLuma = image.averageLuma
      report.ok = report.error == nil && (report.durationSeconds ?? 0) > 0.5 && (report.videoTracks ?? 0) > 0
    } catch {
      report.error = (report.error.map { $0 + "; " } ?? "") + "reading file: \(error)"
    }
    return report
  }
}

extension CGImage {
  /// 0 (black) to 1 (white), over a downscaled copy.
  var averageLuma: Double? {
    let width = 16, height = 16
    var pixels = [UInt8](repeating: 0, count: width * height)
    guard let context = CGContext(data: &pixels, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGImageAlphaInfo.none.rawValue) else {
      return nil
    }
    context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
    return Double(pixels.reduce(0) { $0 + Int($1) }) / Double(pixels.count) / 255
  }
}

// MARK: Names

extension AVCaptureVideoOrientation {
  init?(_ interfaceOrientation: UIInterfaceOrientation) {
    switch interfaceOrientation {
    case .portrait: self = .portrait
    case .portraitUpsideDown: self = .portraitUpsideDown
    case .landscapeLeft: self = .landscapeLeft
    case .landscapeRight: self = .landscapeRight
    default: return nil
    }
  }

  /// videoOrientation's equivalent videoRotationAngle.
  var rotationAngle: Double {
    switch self {
    case .portrait: return 90
    case .portraitUpsideDown: return 270
    case .landscapeRight: return 0
    case .landscapeLeft: return 180
    @unknown default: return 90
    }
  }

  var name: String {
    switch self {
    case .portrait: return "portrait"
    case .portraitUpsideDown: return "portraitUpsideDown"
    case .landscapeRight: return "landscapeRight"
    case .landscapeLeft: return "landscapeLeft"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension AVCaptureSession.InterruptionReason {
  var name: String {
    switch self {
    case .videoDeviceNotAvailableInBackground: return "videoDeviceNotAvailableInBackground"
    case .audioDeviceInUseByAnotherClient: return "audioDeviceInUseByAnotherClient"
    case .videoDeviceInUseByAnotherClient: return "videoDeviceInUseByAnotherClient"
    case .videoDeviceNotAvailableWithMultipleForegroundApps: return "videoDeviceNotAvailableWithMultipleForegroundApps"
    case .videoDeviceNotAvailableDueToSystemPressure: return "videoDeviceNotAvailableDueToSystemPressure"
    case .sensitiveContentMitigationActivated: return "sensitiveContentMitigationActivated"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}
