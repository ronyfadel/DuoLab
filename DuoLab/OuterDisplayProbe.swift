import SwiftUI
import AVFoundation
import AVKit
import Combine

/// What the iPhone Duo's outer display accessory did: whether the system offered it, when its
/// content appeared and went, how big it was, which scene hosted it, how smoothly it drew, and
/// which cameras the system says face away from the inner display.
final class OuterDisplayState: ObservableObject {
  static let shared = OuterDisplayState()

  @Published var isEnabled = true {
    didSet { logEvent("outer", "accessory isEnabled set", ["isEnabled": "\(isEnabled)"]) }
  }
  @Published var isAvailable = false
  @Published var contentVisible = false
  @Published var contentSize: String = "-"
  @Published var contentSafeArea: String = "-"
  @Published var hostScene: [String: String] = [:]
  @Published var framesPerSecond: Double = 0
  @Published var backwardFacing: [String] = []
  @Published var forwardFacing: [String] = []
  @Published var directionUpdates = 0

  struct Report: Codable {
    var accessoryRegistered: Bool
    var isEnabled: Bool
    var isAvailable: Bool
    var contentVisible: Bool
    var contentSize: String
    var contentSafeArea: String
    var hostScene: [String: String]
    var framesPerSecond: Double
    var backwardFacingCameras: [String]
    var forwardFacingCameras: [String]
    var directionUpdates: Int
  }

  var report: Report {
    Report(accessoryRegistered: Self.accessorySupported, isEnabled: isEnabled, isAvailable: isAvailable,
           contentVisible: contentVisible, contentSize: contentSize, contentSafeArea: contentSafeArea,
           hostScene: hostScene, framesPerSecond: framesPerSecond, backwardFacingCameras: backwardFacing,
           forwardFacingCameras: forwardFacing, directionUpdates: directionUpdates)
  }

  static var accessorySupported: Bool {
    if #available(iOS 27.1, *) { return true }
    return false
  }

  // frame rate of the accessory's animation, measured over each second
  private var frameCount = 0
  private var frameWindowStart = CACurrentMediaTime()
  func accessoryDidDrawFrame() {
    frameCount += 1
    let now = CACurrentMediaTime()
    if now - frameWindowStart >= 1 {
      framesPerSecond = Double(frameCount) / (now - frameWindowStart)
      frameCount = 0
      frameWindowStart = now
    }
  }
}

extension View {
  /// Registers a camera capture accessory exactly as TeleprompterX does (SwiftUI sceneAccessory
  /// + CameraCaptureAccessory(isEnabled:) + onAvailabilityChange), with a test card as content.
  @ViewBuilder
  func outerDisplayProbe() -> some View {
    if #available(iOS 27.1, *) {
      modifier(OuterDisplayProbeModifier())
    } else {
      self
    }
  }
}

@available(iOS 27.1, *)
private struct OuterDisplayProbeModifier: ViewModifier {
  @ObservedObject var state = OuterDisplayState.shared

  func body(content: Content) -> some View {
    content
      .background(CameraDirectionReader())
      .sceneAccessory {
        CameraCaptureAccessory(isEnabled: $state.isEnabled) {
          OuterDisplayTestCard()
        }
        .onAvailabilityChange { isAvailable in
          logEvent("outer", "accessory availability changed", ["isAvailable": "\(isAvailable)",
                                                          "sessionRunning": "\(CaptureLab.shared.session.isRunning)",
                                                          "camera": CaptureLab.shared.currentCamera?.label ?? "-",
                                                          "pose": DeviceState.shared.poseLabel])
          OuterDisplayState.shared.isAvailable = isAvailable
        }
      }
  }
}

/// The outer display's content: easy to describe over email. Corner marks show clipping, the
/// arrow shows rotation or mirroring, the counter and scrolling lines show it keeps drawing.
@available(iOS 27.1, *)
struct OuterDisplayTestCard: View {
  @ObservedObject var state = OuterDisplayState.shared
  @ObservedObject var lab = CaptureLab.shared

  var body: some View {
    GeometryReader { proxy in
      TimelineView(.animation) { timeline in
        let t = timeline.date.timeIntervalSinceReferenceDate
        ZStack {
          Color.black
          scrollingLines(t: t, height: proxy.size.height)
          VStack(spacing: 8) {
            Image(systemName: "arrow.up")
              .font(.system(size: 44, weight: .bold))
            Text("TOP")
              .font(.system(size: 28, weight: .heavy))
            Text(lab.isRecording ? "● REC" : (lab.isRunning ? "CAMERA ON" : "CAMERA OFF"))
              .font(.system(size: 22, weight: .bold, design: .monospaced))
              .foregroundStyle(lab.isRecording ? .red : .green)
            Text(String(format: "%.1f", t.truncatingRemainder(dividingBy: 1000)))
              .font(.system(size: 34, weight: .bold, design: .monospaced))
              .foregroundStyle(.yellow)
            Text("\(Int(proxy.size.width))×\(Int(proxy.size.height)) pt")
              .font(.system(size: 18, design: .monospaced))
          }
          .foregroundStyle(.white)
          cornerMarks
        }
        .onChange(of: t) { _, _ in state.accessoryDidDrawFrame() }
      }
      .onAppear {
        state.contentVisible = true
        state.contentSize = "\(proxy.size)"
        state.contentSafeArea = "\(proxy.safeAreaInsets)"
        logEvent("outer", "accessory content appeared", ["size": "\(proxy.size)", "safeArea": "\(proxy.safeAreaInsets)",
                                                    "camera": CaptureLab.shared.currentCamera?.label ?? "-",
                                                    "pose": DeviceState.shared.poseLabel])
      }
      .onDisappear {
        state.contentVisible = false
        logEvent("outer", "accessory content disappeared", ["pose": DeviceState.shared.poseLabel])
      }
      .onChange(of: proxy.size) { _, size in
        state.contentSize = "\(size)"
        logEvent("outer", "accessory content resized", ["size": "\(size)", "safeArea": "\(proxy.safeAreaInsets)"])
      }
    }
    .background(HostSceneReader())
    .ignoresSafeArea()
  }

  private func scrollingLines(t: Double, height: CGFloat) -> some View {
    // a teleprompter-like crawl: 40 pt/s
    let lineHeight: CGFloat = 36
    let offset = CGFloat(t * 40).truncatingRemainder(dividingBy: lineHeight * 10)
    return VStack(alignment: .leading, spacing: 0) {
      ForEach(0..<40, id: \.self) { index in
        Text("Line \(index % 10 + 1): the quick brown fox jumps over the lazy dog")
          .font(.system(size: 22, weight: .semibold))
          .foregroundStyle(.white.opacity(0.25))
          .frame(height: lineHeight, alignment: .leading)
          .lineLimit(1)
      }
    }
    .offset(y: -offset)
    .frame(maxHeight: .infinity, alignment: .top)
    .clipped()
  }

  private var cornerMarks: some View {
    let labels = [("TL", Alignment.topLeading), ("TR", .topTrailing), ("BL", .bottomLeading), ("BR", .bottomTrailing)]
    return ZStack {
      ForEach(labels, id: \.0) { label, alignment in
        Text(label)
          .font(.system(size: 16, weight: .black, design: .monospaced))
          .padding(4)
          .background(Color.red)
          .foregroundStyle(.white)
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
      }
    }
  }
}

/// Logs the scene the accessory content lands in (its role, screen and orientation).
private struct HostSceneReader: UIViewRepresentable {
  func makeUIView(context: Context) -> ReaderView { ReaderView() }
  func updateUIView(_ uiView: ReaderView, context: Context) {}

  final class ReaderView: UIView {
    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard let window, let scene = window.windowScene else {
        return
      }
      let info: [String: String] = [
        "role": scene.session.role.rawValue,
        "screenBounds": "\(scene.screen.bounds)",
        "screenNativeBounds": "\(scene.screen.nativeBounds)",
        "screenScale": "\(scene.screen.scale)",
        "screenIsMain": "\(scene.screen == UIScreen.main)",
        "interfaceOrientation": scene.interfaceOrientation.name,
        "windowBounds": "\(window.bounds)",
        "safeArea": "\(window.safeAreaInsets)",
        "maximumFramesPerSecond": "\(scene.screen.maximumFramesPerSecond)",
        "activationState": scene.activationState.name,
      ]
      logEvent("outer", "accessory hosted in scene", info)
      DispatchQueue.main.async {
        OuterDisplayState.shared.hostScene = info
        DeviceState.shared.refreshScenes()
      }
    }
  }
}

/// AVCaptureDeviceDirectionCoordinator over every camera type (TeleprompterX asks for its back
/// camera types only): which cameras face away from the inner display, which toward it.
@available(iOS 27.1, *)
private struct CameraDirectionReader: UIViewRepresentable {
  func makeUIView(context: Context) -> ReaderView {
    let view = ReaderView()
    view.isUserInteractionEnabled = false
    return view
  }

  func updateUIView(_ uiView: ReaderView, context: Context) {}

  final class ReaderView: UIView {
    private var coordinator: AVCaptureDeviceDirectionCoordinator?

    override func didMoveToWindow() {
      super.didMoveToWindow()
      guard window != nil, coordinator == nil else { return }
      coordinator = AVCaptureDeviceDirectionCoordinator(view: self, deviceTypes: CameraInventory.allVideoDeviceTypes) { map in
        let backward = map.backwardFacingDeviceDescriptors.map(\.label)
        let forward = map.forwardFacingDeviceDescriptors.map(\.label)
        logEvent("direction", "camera directions changed", [
          "backwardFacing (films the outer display side)": backward.joined(separator: " | "),
          "forwardFacing (films the person at the inner display)": forward.joined(separator: " | "),
          "pose": DeviceState.shared.poseLabel,
        ])
        DispatchQueue.main.async {
          let state = OuterDisplayState.shared
          state.backwardFacing = backward
          state.forwardFacing = forward
          state.directionUpdates += 1
        }
      }
      if let initial = coordinator?.deviceDirections {
        logEvent("direction", "initial camera directions", [
          "backwardFacing": initial.backwardFacingDeviceDescriptors.map(\.label).joined(separator: " | "),
          "forwardFacing": initial.forwardFacingDeviceDescriptors.map(\.label).joined(separator: " | "),
        ])
      }
    }
  }
}

@available(iOS 27.1, *)
extension AVCaptureDeviceDescriptor {
  var label: String {
    "\(localizedName) [\(deviceType.shortName), \(position.name)] \(uniqueID)"
  }
}
