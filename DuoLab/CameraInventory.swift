import AVFoundation
import UIKit

/// Every camera the phone has, everything AVFoundation says about each, and what Teleprompter
/// (as shipped, Nov 2026) would list and pick out of them.
struct CameraInventory: Codable {
  var allDeviceTypesAsked: [String]
  var cameras: [CameraInfo]
  /// What `AVDeviceStore` in TeleprompterX asks for and keeps (Camera.oneBackCamera).
  var teleprompterAskedTypes: [String]
  var teleprompterCameraIDs: [String]
  /// Cameras this phone has that Teleprompter's camera menu can't show.
  var missingFromTeleprompter: [String]
  /// CaptureSession.defaultCamera with no saved camera: what a first launch opens on.
  var teleprompterDefaultCameraID: String?
  var systemPreferredCamera: String?
  var userPreferredCamera: String?
  var defaultVideoDevice: String?
  var multiCamSupported: Bool
  var multiCamDeviceSets: [[String]]
  var pose: String

  /// All camera types, the newest (iPhone Duo, iOS 27.1) included.
  static var allVideoDeviceTypes: [AVCaptureDevice.DeviceType] {
    var types: [AVCaptureDevice.DeviceType] = [
      .builtInWideAngleCamera,
      .builtInUltraWideCamera,
      .builtInTelephotoCamera,
      .builtInDualCamera,
      .builtInDualWideCamera,
      .builtInTripleCamera,
      .builtInTrueDepthCamera,
      .builtInLiDARDepthCamera,
      .external,
      .continuityCamera,
    ]
    if #available(iOS 27.1, *) {
      types += [.builtInInnerUltraWideCamera, .builtInOuterUltraWideCamera]
    }
    return types
  }

  /// TeleprompterX's AVDeviceStore on iOS: Camera.backCameraPriority + external + continuity.
  static let teleprompterBackCameraPriority: [AVCaptureDevice.DeviceType] = [
    .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
  ]
  static var teleprompterDeviceTypes: [AVCaptureDevice.DeviceType] {
    teleprompterBackCameraPriority + [.external, .continuityCamera]
  }

  /// Camera.oneBackCamera, copied from TeleprompterX.
  static func teleprompterOneBackCamera(of devices: [AVCaptureDevice]) -> [AVCaptureDevice] {
    let builtInBack = devices.filter { $0.position == .back && teleprompterBackCameraPriority.contains($0.deviceType) }
    let best = teleprompterBackCameraPriority.lazy.compactMap { type in builtInBack.first { $0.deviceType == type } }.first
    return devices.filter { !builtInBack.contains($0) || $0 == best }
  }

  /// CaptureSession.defaultCamera(cameras:defaultCameraId: nil), copied from TeleprompterX.
  static func teleprompterDefaultCamera(of devices: [AVCaptureDevice]) -> AVCaptureDevice? {
    let front = devices.filter { $0.position == .front }
    if let first = front.first {
      return front.first(where: { $0.localizedName.contains("FaceTime") }) ?? first
    }
    return devices.first
  }

  static func teleprompterSortedCameras(_ devices: [AVCaptureDevice]) -> [AVCaptureDevice] {
    func order(_ device: AVCaptureDevice) -> Int {
      switch device.position {
      case .front: return 0
      case .back: return 1
      default: return 3
      }
    }
    return devices.sorted { lhs, rhs in
      order(lhs) == order(rhs) ? lhs.localizedName < rhs.localizedName : order(lhs) < order(rhs)
    }
  }

  static func discoverAll() -> [AVCaptureDevice] {
    AVCaptureDevice.DiscoverySession(deviceTypes: allVideoDeviceTypes, mediaType: .video, position: .unspecified).devices
  }

  static func teleprompterCameras() -> [AVCaptureDevice] {
    let devices = AVCaptureDevice.DiscoverySession(deviceTypes: teleprompterDeviceTypes, mediaType: .video,
                                                   position: .unspecified).devices
    return teleprompterSortedCameras(teleprompterOneBackCamera(of: devices))
  }

  static func take() -> CameraInventory {
    let all = discoverAll()
    let teleprompter = teleprompterCameras()
    let teleprompterIDs = Set(teleprompter.map(\.uniqueID))

    // A lens that Teleprompter's back camera switches to isn't missing; a camera nothing reaches is.
    let reachable = teleprompterIDs.union(teleprompter.flatMap { $0.constituentDevices.map(\.uniqueID) })
    let missing = all.filter { !reachable.contains($0.uniqueID) }

    let multiCamSets = AVCaptureMultiCamSession.isMultiCamSupported
      ? AVCaptureDevice.DiscoverySession(deviceTypes: allVideoDeviceTypes, mediaType: .video, position: .unspecified)
        .supportedMultiCamDeviceSets.map { $0.map(\.label).sorted() }
      : []

    let inventory = CameraInventory(
      allDeviceTypesAsked: allVideoDeviceTypes.map(\.rawValue),
      cameras: all.map { CameraInfo(device: $0, inTeleprompter: teleprompterIDs.contains($0.uniqueID)) },
      teleprompterAskedTypes: teleprompterDeviceTypes.map(\.rawValue),
      teleprompterCameraIDs: teleprompter.map(\.uniqueID),
      missingFromTeleprompter: missing.map(\.label),
      teleprompterDefaultCameraID: teleprompterDefaultCamera(of: teleprompter)?.uniqueID,
      systemPreferredCamera: AVCaptureDevice.systemPreferredCamera?.label,
      userPreferredCamera: AVCaptureDevice.userPreferredCamera?.label,
      defaultVideoDevice: AVCaptureDevice.default(for: .video)?.label,
      multiCamSupported: AVCaptureMultiCamSession.isMultiCamSupported,
      multiCamDeviceSets: multiCamSets,
      pose: DeviceState.shared.poseLabel)

    logEvent("inventory", "cameras found", [
      "all": all.map(\.label).joined(separator: " | "),
      "teleprompter": teleprompter.map(\.label).joined(separator: " | "),
      "missingFromTeleprompter": inventory.missingFromTeleprompter.joined(separator: " | "),
      "teleprompterDefault": teleprompterDefaultCamera(of: teleprompter)?.label ?? "nil",
    ])
    return inventory
  }
}

struct CameraInfo: Codable, Identifiable {
  var id: String { uniqueID }
  var uniqueID: String
  var localizedName: String
  var deviceType: String
  var position: String
  var modelID: String
  var manufacturer: String
  var isVirtualDevice: Bool
  var constituentDevices: [String]
  var switchOverZoomFactors: [Double]
  var minAvailableZoom: Double
  var maxAvailableZoom: Double
  var displayZoomMultiplier: Double
  var isConnected: Bool
  var isSuspended: Bool
  var hasTorch: Bool
  var hasFlash: Bool
  var isCenterStageActive: Bool
  var inTeleprompter: Bool
  var activeFormat: String
  /// The lens buttons Teleprompter computes from the active format (CaptureSession.updateZoomLenses).
  var teleprompterLensesForActiveFormat: [String]
  /// The same for the format Teleprompter picks at its default 1080p, 30 fps.
  var teleprompterFormat1080p30: String?
  var teleprompterLenses1080p30: [String]
  var formatCount: Int
  var formats: [String]

  init(device: AVCaptureDevice, inTeleprompter: Bool) {
    uniqueID = device.uniqueID
    localizedName = device.localizedName
    deviceType = device.deviceType.rawValue
    position = device.position.name
    modelID = device.modelID
    manufacturer = device.manufacturer
    isVirtualDevice = device.isVirtualDevice
    constituentDevices = device.constituentDevices.map(\.label)
    switchOverZoomFactors = device.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue)
    minAvailableZoom = Double(device.minAvailableVideoZoomFactor)
    maxAvailableZoom = Double(device.maxAvailableVideoZoomFactor)
    displayZoomMultiplier = Double(device.displayVideoZoomFactorMultiplier)
    isConnected = device.isConnected
    isSuspended = device.isSuspended
    hasTorch = device.hasTorch
    hasFlash = device.hasFlash
    isCenterStageActive = device.isCenterStageActive
    self.inTeleprompter = inTeleprompter
    activeFormat = device.activeFormat.summary
    teleprompterLensesForActiveFormat = TeleprompterLenses.lenses(device: device, format: device.activeFormat).map(\.label)
    let format1080 = TeleprompterLenses.format(on: device, width: 1920, height: 1080, frameRate: 30)
    teleprompterFormat1080p30 = format1080?.summary
    teleprompterLenses1080p30 = format1080.map { TeleprompterLenses.lenses(device: device, format: $0).map(\.label) } ?? []
    formatCount = device.formats.count
    formats = device.formats.map(\.summary)
  }
}

/// TeleprompterX's lens buttons (CaptureSession.updateZoomLenses), reproduced for any format.
enum TeleprompterLenses {
  struct Lens: Hashable {
    var deviceFactor: CGFloat
    var displayFactor: CGFloat
    var label: String {
      String(format: "%.2gx (device %.3g)", displayFactor, deviceFactor)
    }
  }

  static func lenses(device: AVCaptureDevice, format: AVCaptureDevice.Format) -> [Lens] {
    let multiplier = device.displayVideoZoomFactorMultiplier
    // maxAvailableVideoZoomFactor follows the active format; use the format's own maximum for the others
    let maximum = format == device.activeFormat
      ? min(device.maxAvailableVideoZoomFactor, format.videoMaxZoomFactor)
      : format.videoMaxZoomFactor
    let minimum = min(device.minAvailableVideoZoomFactor, maximum)

    var factors: [CGFloat] = [1]
    factors += device.virtualDeviceSwitchOverVideoZoomFactors.map { CGFloat($0.doubleValue) }
    factors += format.secondaryNativeResolutionZoomFactors.map { CGFloat($0) }

    var lenses: [Lens] = []
    for factor in factors.sorted() where factor >= minimum && factor <= maximum {
      if let last = lenses.last, factor / last.deviceFactor < 1.05 {
        continue
      }
      lenses.append(Lens(deviceFactor: factor, displayFactor: factor * multiplier))
    }
    return lenses
  }

  /// The format Teleprompter would set for a resolution and frame rate (CaptureSession.format(supporting:)),
  /// approximated: same dimensions, the 420v/x420 kind the session preset picks, lowest top frame rate.
  static func format(on device: AVCaptureDevice, width: Int32, height: Int32, frameRate: Double) -> AVCaptureDevice.Format? {
    let candidates = device.formats.filter { format in
      let dimensions = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
      return dimensions.width == width && dimensions.height == height
        && format.videoSupportedFrameRateRanges.contains { $0.minFrameRate <= frameRate && frameRate <= $0.maxFrameRate }
    }
    let lowestTop = candidates.map(\.highestFrameRate).min()
    return candidates.first { $0.highestFrameRate == lowestTop && $0.mediaSubTypeString == "420v" }
      ?? candidates.first { $0.highestFrameRate == lowestTop }
  }
}

// MARK: Descriptions

extension AVCaptureDevice {
  var label: String {
    "\(localizedName) [\(deviceType.shortName), \(position.name)] \(uniqueID)"
  }
}

extension AVCaptureDevice.DeviceType {
  var shortName: String {
    rawValue.replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "")
      .replacingOccurrences(of: "AVCaptureDeviceType", with: "")
  }
}

extension AVCaptureDevice.Position {
  var name: String {
    switch self {
    case .front: return "front"
    case .back: return "back"
    case .unspecified: return "unspecified"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension AVCaptureDevice.Format {
  var highestFrameRate: Double {
    videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 0
  }

  var mediaSubTypeString: String {
    let code = CMFormatDescriptionGetMediaSubType(formatDescription)
    let bytes = [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }
    return String(bytes: bytes, encoding: .ascii) ?? "\(code)"
  }

  var summary: String {
    let dimensions = CMVideoFormatDescriptionGetDimensions(formatDescription)
    let rates = videoSupportedFrameRateRanges.map { String(format: "%g-%g", $0.minFrameRate, $0.maxFrameRate) }
      .joined(separator: ",")
    var parts = ["\(dimensions.width)x\(dimensions.height)", mediaSubTypeString, "\(rates)fps",
                 String(format: "maxZoom %.3g", videoMaxZoomFactor)]
    if !secondaryNativeResolutionZoomFactors.isEmpty {
      parts.append("secondaryNative \(secondaryNativeResolutionZoomFactors.map { String(format: "%g", $0) })")
    }
    if isVideoHDRSupported { parts.append("HDR") }
    if isMultiCamSupported { parts.append("multiCam") }
    if isCenterStageSupported { parts.append("centerStage") }
    if isVideoBinned { parts.append("binned") }
    if !supportedColorSpaces.isEmpty {
      parts.append("colorSpaces \(supportedColorSpaces.map(\.rawValue))")
    }
    let stabilization = [AVCaptureVideoStabilizationMode.standard, .cinematic, .cinematicExtended]
      .filter { isVideoStabilizationModeSupported($0) }
    if !stabilization.isEmpty {
      parts.append("stab \(stabilization.map(\.rawValue))")
    }
    return parts.joined(separator: " ")
  }
}
