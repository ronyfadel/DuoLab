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

## Running it (on your own iPhone Duo, signed with your account)

Needs Xcode 27.1 or later (the iOS 27.1 SDK) and an iPhone Duo on iOS 27.1+.

1. Open `Signing.xcconfig` and fill in `DEVELOPMENT_TEAM` (your team ID) and `BUNDLE_ID_PREFIX`
   (any reverse-DNS prefix you own, e.g. `com.yourname`). A free personal team works.
2. Open `DuoLab.xcodeproj`, pick your iPhone Duo as the destination, and Run (⌘R).
3. In the app: run the folded sweep, then the open sweep, then the Outer display screen (answer the
   questions there), then **Create report** and send the JSON file to support@fadel.io.

The app uses the camera and microphone only for the short test clips. The clips are deleted
straight after they're read back; the report keeps a small thumbnail of each, plus camera details
and a log. No contacts, photos or location.

(`project.yml` is the XcodeGen spec the project was generated from; you don't need XcodeGen.)
