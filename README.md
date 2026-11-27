# Duo Lab

A diagnostic app to send to TeleprompterX users on iPhone Duo (iPhone19,4, iOS 27.1+). It reproduces
Teleprompter's camera, recording and outer-display setup and exports one JSON report.

What it checks:
- **Cameras**: discovers every camera type, including the Duo-only `builtInInnerUltraWideCamera` /
  `builtInOuterUltraWideCamera` (iOS 27.1), and diffs that against what TeleprompterX's `AVDeviceStore`
  lists (`Camera.backCameraPriority + external + continuity`, `oneBackCamera`) and opens on first launch.
  Per camera: constituents, switch-over factors, display zoom multiplier, every format, and the lens
  buttons Teleprompter would compute (`updateZoomLenses`).
- **Sweep** (run once folded, once open): each camera is set up like Teleprompter's (1080p preset, 30 fps,
  mic, `AVCaptureMovieFileOutput`), every lens button is ramped to, and a 2 s clip is recorded at each,
  then read back (duration, tracks, size, transform, a 320 px thumbnail, mean luma). One more clip per
  camera uses `RotationCoordinator`'s angle, to compare with Teleprompter's interface-orientation angle.
- **Outer display**: registers `CameraCaptureAccessory(isEnabled:)` exactly as Teleprompter does, with a
  test card (corner marks, up arrow, counter, crawling lines). Logs availability, appear/disappear, size,
  host scene role/screen, fps, and `AVCaptureDeviceDirectionCoordinator` over all camera types. Checks
  the accessory per camera, records while it shows, and asks the user six yes/no questions.
- **Log**: hinge (`UIHingeInteraction`), scene connect/activate, orientation, session errors and
  interruptions, active lens, thermal state.

Same scene setup as TeleprompterX: `UIApplicationSupportsMultipleScenes = NO` (DuoLab/Info.plist).

Build: `xcodegen generate`, then archive the DuoLab scheme (bundle ID `io.fadel.DuoLab`, team KUC6B4JW25).
