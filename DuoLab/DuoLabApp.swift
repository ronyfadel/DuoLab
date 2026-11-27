import SwiftUI
import AVFoundation

@main
struct DuoLabApp: App {
  init() {
    DeviceState.shared.start()
    logEvent("app", "launched", DeviceState.shared.snapshot())
  }

  var body: some Scene {
    WindowGroup {
      ContentView()
        .background(HingeReader().allowsHitTesting(false))
        .outerDisplayProbe()
        .preferredColorScheme(.dark)
    }
  }
}

/// The capture session's picture, the way Teleprompter's studio shows it.
struct CameraPreview: UIViewRepresentable {
  func makeUIView(context: Context) -> PreviewView {
    let view = PreviewView()
    view.previewLayer.session = CaptureLab.shared.session
    view.previewLayer.videoGravity = .resizeAspect
    CaptureLab.shared.previewLayer = view.previewLayer
    return view
  }

  func updateUIView(_ uiView: PreviewView, context: Context) {}

  final class PreviewView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
  }
}
