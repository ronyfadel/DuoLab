import UIKit
import SwiftUI
import Combine

/// The phone, its displays, its scenes and its hinge, as they are now. Every change is logged.
final class DeviceState: ObservableObject {
  static let shared = DeviceState()

  @Published var hingeStatus: String = "unknown (no hinge update yet)"
  @Published var hingeAngle: Double?
  @Published private(set) var scenes: [SceneInfo] = []

  private var subscriptions = Set<AnyCancellable>()

  struct SceneInfo: Codable, Hashable {
    var role: String
    var activationState: String
    var screenBounds: String
    var screenNativeBounds: String
    var screenScale: Double
    var interfaceOrientation: String
    var windowCount: Int
    var keyWindowBounds: String?
    var safeAreaInsets: String?
    var horizontalSizeClass: String
    var verticalSizeClass: String
    var title: String
  }

  static var modelIdentifier: String {
    var size = 0
    sysctlbyname("hw.machine", nil, &size, nil, 0)
    var machine = [CChar](repeating: 0, count: size)
    sysctlbyname("hw.machine", &machine, &size, nil, 0)
    let identifier = String(cString: machine)
    if identifier.hasPrefix("arm64") || identifier.hasPrefix("x86"),
       let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
      return "\(simulated) (Simulator)"
    }
    return identifier
  }

  func start() {
    let center = NotificationCenter.default
    let sceneEvents: [(Notification.Name, String)] = [
      (UIScene.willConnectNotification, "scene will connect"),
      (UIScene.didDisconnectNotification, "scene did disconnect"),
      (UIScene.didActivateNotification, "scene did activate"),
      (UIScene.willDeactivateNotification, "scene will deactivate"),
      (UIScene.willEnterForegroundNotification, "scene will enter foreground"),
      (UIScene.didEnterBackgroundNotification, "scene did enter background"),
    ]
    for (name, message) in sceneEvents {
      center.publisher(for: name)
        .receive(on: DispatchQueue.main)
        .sink { [weak self] note in
          var data: [String: String] = [:]
          if let scene = note.object as? UIScene {
            data["role"] = scene.session.role.rawValue
            data["sessionID"] = scene.session.persistentIdentifier
            if let windowScene = scene as? UIWindowScene {
              data["screenBounds"] = "\(windowScene.screen.bounds)"
              data["orientation"] = windowScene.interfaceOrientation.name
            }
          }
          logEvent("scene", message, data)
          self?.refreshScenes()
        }
        .store(in: &subscriptions)
    }

    center.publisher(for: UIDevice.orientationDidChangeNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        logEvent("device", "orientation changed", ["orientation": UIDevice.current.orientation.name])
        self?.refreshScenes()
      }
      .store(in: &subscriptions)
    UIDevice.current.beginGeneratingDeviceOrientationNotifications()

    center.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
      .sink { _ in logEvent("device", "thermal state changed", ["state": ProcessInfo.processInfo.thermalState.name]) }
      .store(in: &subscriptions)

    refreshScenes()
  }

  func refreshScenes() {
    scenes = UIApplication.shared.connectedScenes.compactMap { scene -> SceneInfo? in
      guard let windowScene = scene as? UIWindowScene else {
        return SceneInfo(role: scene.session.role.rawValue, activationState: scene.activationState.name,
                         screenBounds: "-", screenNativeBounds: "-", screenScale: 0, interfaceOrientation: "-",
                         windowCount: 0, keyWindowBounds: nil, safeAreaInsets: nil,
                         horizontalSizeClass: "-", verticalSizeClass: "-", title: scene.title ?? "")
      }
      let window = windowScene.keyWindow ?? windowScene.windows.first
      let traits = windowScene.traitCollection
      return SceneInfo(role: scene.session.role.rawValue,
                       activationState: scene.activationState.name,
                       screenBounds: "\(windowScene.screen.bounds)",
                       screenNativeBounds: "\(windowScene.screen.nativeBounds)",
                       screenScale: windowScene.screen.scale,
                       interfaceOrientation: windowScene.interfaceOrientation.name,
                       windowCount: windowScene.windows.count,
                       keyWindowBounds: window.map { "\($0.bounds)" },
                       safeAreaInsets: window.map { "\($0.safeAreaInsets)" },
                       horizontalSizeClass: traits.horizontalSizeClass.name,
                       verticalSizeClass: traits.verticalSizeClass.name,
                       title: scene.title ?? "")
    }
  }

  func hingeDidUpdate(status: String, angle: Double?) {
    let statusChanged = status != hingeStatus
    hingeStatus = status
    hingeAngle = angle
    // the angle moves continuously while folding: log status changes, and angles in 10° steps
    let bucket = Int((angle ?? 0) / 10)
    if statusChanged || bucket != lastLoggedAngleBucket {
      lastLoggedAngleBucket = bucket
      logEvent("hinge", "hinge update", ["status": status, "angle": angle.map { String(format: "%.1f", $0) } ?? "nil"])
      refreshScenes()
    }
  }
  private var lastLoggedAngleBucket = Int.min

  /// A short label for the pose, recorded with each test.
  var poseLabel: String {
    if let hingeAngle {
      return "\(hingeStatus) @ \(Int(hingeAngle.rounded()))°"
    }
    return hingeStatus
  }

  func snapshot() -> [String: String] {
    let device = UIDevice.current
    return [
      "model": Self.modelIdentifier,
      "systemName": device.systemName,
      "systemVersion": device.systemVersion,
      "osBuild": ProcessInfo.processInfo.operatingSystemVersionString,
      "appVersion": "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] ?? "?"))",
      "locale": Locale.current.identifier,
      "thermalState": ProcessInfo.processInfo.thermalState.name,
      "lowPowerMode": "\(ProcessInfo.processInfo.isLowPowerModeEnabled)",
      "hingeStatus": hingeStatus,
      "hingeAngle": hingeAngle.map { String(format: "%.1f", $0) } ?? "nil",
      "deviceOrientation": device.orientation.name,
      "mainScreenBounds": "\(UIScreen.main.bounds)",
      "supportsMultipleScenes": "\(UIApplication.shared.supportsMultipleScenes)",
    ]
  }
}

/// Feeds the hinge state into DeviceState. UIHingeInteraction is iOS 27.1+; it reports nothing
/// on phones without a hinge.
struct HingeReader: UIViewRepresentable {
  func makeUIView(context: Context) -> UIView {
    let view = UIView()
    view.isUserInteractionEnabled = false
    if #available(iOS 27.1, *) {
      let interaction = UIHingeInteraction { _, update in
        guard let hinge = update.hinge else {
          DeviceState.shared.hingeDidUpdate(status: "no hinge in this hierarchy", angle: nil)
          return
        }
        DeviceState.shared.hingeDidUpdate(status: hinge.status.name, angle: Double(hinge.angle))
      }
      view.addInteraction(interaction)
    } else {
      DispatchQueue.main.async {
        DeviceState.shared.hingeDidUpdate(status: "UIHingeInteraction needs iOS 27.1", angle: nil)
      }
    }
    return view
  }

  func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: Names

@available(iOS 27.1, *)
extension UIHinge.Status {
  var name: String {
    switch self {
    case .unknown: return "unknown"
    case .closed: return "closed"
    case .partiallyOpen: return "partiallyOpen"
    case .fullyOpen: return "fullyOpen"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension UIInterfaceOrientation {
  var name: String {
    switch self {
    case .portrait: return "portrait"
    case .portraitUpsideDown: return "portraitUpsideDown"
    case .landscapeLeft: return "landscapeLeft"
    case .landscapeRight: return "landscapeRight"
    case .unknown: return "unknown"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension UIDeviceOrientation {
  var name: String {
    switch self {
    case .portrait: return "portrait"
    case .portraitUpsideDown: return "portraitUpsideDown"
    case .landscapeLeft: return "landscapeLeft"
    case .landscapeRight: return "landscapeRight"
    case .faceUp: return "faceUp"
    case .faceDown: return "faceDown"
    case .unknown: return "unknown"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension UIScene.ActivationState {
  var name: String {
    switch self {
    case .foregroundActive: return "foregroundActive"
    case .foregroundInactive: return "foregroundInactive"
    case .background: return "background"
    case .unattached: return "unattached"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension UIUserInterfaceSizeClass {
  var name: String {
    switch self {
    case .compact: return "compact"
    case .regular: return "regular"
    case .unspecified: return "unspecified"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}

extension ProcessInfo.ThermalState {
  var name: String {
    switch self {
    case .nominal: return "nominal"
    case .fair: return "fair"
    case .serious: return "serious"
    case .critical: return "critical"
    @unknown default: return "raw(\(rawValue))"
    }
  }
}
