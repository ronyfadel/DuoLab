import SwiftUI
import AVFoundation

struct ContentView: View {
  @ObservedObject var runner = TestRunner.shared
  @ObservedObject var device = DeviceState.shared
  @ObservedObject var outer = OuterDisplayState.shared
  @ObservedObject var lab = CaptureLab.shared
  @State private var exportedURL: URL?
  @State private var exportError: String?

  var body: some View {
    NavigationStack {
      List {
        Section {
          Text("Duo Lab checks how your iPhone's cameras, recording and outer display behave, so the next Teleprompter update works properly on your phone. It takes about 5 minutes. Nothing leaves your phone until you send the report.")
            .font(.callout)
            .foregroundStyle(.secondary)
        }

        statusSection
        stepsSection

        Section("Your notes") {
          TextField("Anything that looked wrong (optional)", text: $runner.notes, axis: .vertical)
            .lineLimit(3...8)
        }

        exportSection

        Section {
          NavigationLink("Event log (\(EventLog.shared.entries.count))") { EventLogView() }
          NavigationLink("Camera details") { InventoryView() }
        }
      }
      .navigationTitle("Duo Lab")
      .safeAreaInset(edge: .bottom) {
        if !runner.status.isEmpty {
          HStack {
            if runner.isBusy { ProgressView().padding(.trailing, 4) }
            Text(runner.status).font(.footnote).lineLimit(2)
            Spacer()
          }
          .padding(12)
          .background(.regularMaterial)
        }
      }
    }
    .task {
      await runner.requestPermissions()
      runner.scanCameras()
      await runner.setUpTeleprompterDefaultBackCamera()
    }
  }

  private var statusSection: some View {
    Section("This phone") {
      LabeledContent("Model", value: DeviceState.modelIdentifier)
      LabeledContent("iOS", value: UIDevice.current.systemVersion)
      LabeledContent("Hinge", value: device.poseLabel)
      LabeledContent("Scenes", value: device.scenes.map { $0.role.replacingOccurrences(of: "UIWindowSceneSessionRole", with: "") }.joined(separator: ", "))
      LabeledContent("Outer display", value: outer.isAvailable ? (outer.contentVisible ? "showing" : "offered, not drawn") : "not offered")
      if let inventory = runner.latestInventory {
        LabeledContent("Cameras", value: "\(inventory.cameras.count) found, Teleprompter sees \(inventory.teleprompterCameraIDs.count)")
        if !inventory.missingFromTeleprompter.isEmpty {
          Text("Teleprompter can't see: " + inventory.missingFromTeleprompter.map { $0.components(separatedBy: " [").first ?? $0 }.joined(separator: ", "))
            .font(.footnote)
            .foregroundStyle(.orange)
        }
      }
    }
  }

  private var stepsSection: some View {
    Section("Tests") {
      VStack(alignment: .leading, spacing: 8) {
        Text("1. Camera sweep, phone folded").font(.headline)
        Text("Close the phone, hold it still and point it at something. Each camera records a few 2-second clips (about a minute).")
          .font(.footnote).foregroundStyle(.secondary)
        Button("Run folded sweep") { Task { await runner.runSweep() } }
          .buttonStyle(.borderedProminent)
          .disabled(runner.isBusy)
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("2. Camera sweep, phone open").font(.headline)
        Text("Open the phone fully and run it again.")
          .font(.footnote).foregroundStyle(.secondary)
        Button("Run open sweep") { Task { await runner.runSweep() } }
          .buttonStyle(.borderedProminent)
          .disabled(runner.isBusy)
      }
      NavigationLink {
        OuterDisplayTestView()
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text("3. Outer display").font(.headline)
          Text("With the phone open, check what shows on the outside screen.")
            .font(.footnote).foregroundStyle(.secondary)
        }
      }
      if !runner.sweeps.isEmpty {
        ForEach(runner.sweeps) { sweep in
          SweepSummaryView(sweep: sweep)
        }
      }
    }
  }

  private var exportSection: some View {
    Section {
      Button("Create report") {
        do {
          exportedURL = try runner.exportReport()
          exportError = nil
        } catch {
          exportError = "\(error)"
        }
      }
      if let exportedURL {
        ShareLink(item: exportedURL) {
          Label("Send report (\(exportedURL.lastPathComponent))", systemImage: "square.and.arrow.up")
        }
      }
      if let exportError {
        Text(exportError).foregroundStyle(.red).font(.footnote)
      }
    } footer: {
      Text("Send the report file by email to support@fadel.io. It contains camera details, test results, small preview pictures of each test clip and a log; no contacts, photos or location.")
    }
  }
}

struct SweepSummaryView: View {
  var sweep: TestRunner.Sweep

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Sweep (\(sweep.pose)): \(sweep.clips.filter(\.ok).count)/\(sweep.clips.count) clips OK, \(sweep.setups.filter { !$0.ok }.count) cameras failed")
        .font(.subheadline.bold())
      ScrollView(.horizontal) {
        HStack {
          ForEach(sweep.clips) { clip in
            ClipThumbnail(clip: clip)
          }
        }
      }
    }
  }
}

struct ClipThumbnail: View {
  var clip: ClipReport

  var body: some View {
    VStack(spacing: 2) {
      if let base64 = clip.thumbnailJPEGBase64, let data = Data(base64Encoded: base64), let image = UIImage(data: data) {
        Image(uiImage: image).resizable().scaledToFit().frame(height: 70)
      } else {
        Image(systemName: "xmark.octagon").frame(width: 50, height: 70).foregroundStyle(.red)
      }
      Text(clip.camera.components(separatedBy: " [").first ?? "")
        .font(.system(size: 9)).lineLimit(1)
      Text(clip.label.replacingOccurrences(of: "sweep ", with: ""))
        .font(.system(size: 9)).lineLimit(1).foregroundStyle(.secondary)
    }
    .frame(width: 80)
  }
}

// MARK: Outer display

struct OuterDisplayTestView: View {
  @ObservedObject var runner = TestRunner.shared
  @ObservedObject var outer = OuterDisplayState.shared
  @ObservedObject var lab = CaptureLab.shared
  @ObservedObject var device = DeviceState.shared
  @State private var cameras: [AVCaptureDevice] = CameraInventory.discoverAll()

  private let questions = [
    "Do you see the Duo Lab test card (arrow, TOP, yellow number) on the outer display?",
    "Is the arrow pointing up, and does the text read normally (not mirrored)?",
    "Do you see all four red corner marks (TL, TR, BL, BR)?",
    "Does the yellow number count smoothly, without freezing?",
    "Does the card stay on the outer display while recording?",
    "Is the picture on the inner display right (not black, not sideways)?",
  ]

  var body: some View {
    List {
      Section {
        CameraPreview()
          .frame(height: 260)
          .listRowInsets(EdgeInsets())
          .overlay(alignment: .bottomLeading) {
            Text("\(lab.currentCamera?.localizedName ?? "no camera") · \(String(format: "%.1f", lab.zoomDisplay))x · lens \(lab.activeConstituent)")
              .font(.caption.monospaced())
              .padding(6)
              .background(.black.opacity(0.6))
          }
        lensButtons
      }

      Section("Outer display") {
        LabeledContent("Pose", value: device.poseLabel)
        LabeledContent("Offered by iOS", value: outer.isAvailable ? "yes" : "no")
        LabeledContent("Card drawn", value: outer.contentVisible ? "yes, \(Int(outer.framesPerSecond)) fps" : "no")
        LabeledContent("Card size", value: outer.contentSize)
        Toggle("Show card (Teleprompter's button)", isOn: $outer.isEnabled)
        if !outer.backwardFacing.isEmpty {
          Text("Facing the outer display side: " + outer.backwardFacing.map { $0.components(separatedBy: " [").first ?? $0 }.joined(separator: ", "))
            .font(.footnote).foregroundStyle(.secondary)
        }
      }

      Section("Cameras") {
        ForEach(cameras, id: \.uniqueID) { camera in
          Button {
            Task { _ = await CaptureLab.shared.setUp(camera) }
          } label: {
            HStack {
              VStack(alignment: .leading) {
                Text(camera.localizedName)
                Text("\(camera.deviceType.shortName), \(camera.position.name)")
                  .font(.caption).foregroundStyle(.secondary)
              }
              Spacer()
              if camera.uniqueID == lab.currentCamera?.uniqueID {
                Image(systemName: "checkmark").foregroundStyle(.tint)
              }
            }
          }
        }
        Button("Check outer display with every camera") {
          Task { await runner.checkOuterDisplayPerCamera() }
        }
        .disabled(runner.isBusy)
      }

      Section("Recording") {
        Button(lab.isRecording ? "Recording…" : "Record 6 s while watching the outer display") {
          Task { await runner.recordWhileOuterDisplayShows() }
        }
        .disabled(runner.isBusy || lab.isRecording)
        ForEach(runner.outerRecordings) { clip in
          HStack {
            ClipThumbnail(clip: clip)
            Text(clip.ok ? "\(String(format: "%.1f", clip.durationSeconds ?? 0)) s, \(clip.naturalSize ?? "")" : (clip.error ?? "failed"))
              .font(.caption)
          }
        }
      }

      Section("Questions (phone open, Back Camera)") {
        ForEach(questions, id: \.self) { question in
          VStack(alignment: .leading, spacing: 6) {
            Text(question).font(.subheadline)
            Picker(question, selection: Binding(
              get: { runner.answers[question] ?? "" },
              set: { runner.answer(question, $0) })) {
                Text("Yes").tag("yes")
                Text("No").tag("no")
                Text("Not sure").tag("not sure")
              }
              .pickerStyle(.segmented)
              .labelsHidden()
          }
        }
      }
    }
    .navigationTitle("Outer display")
    .onAppear { cameras = CameraInventory.discoverAll() }
  }

  private var lensButtons: some View {
    HStack {
      ForEach(lab.lenses, id: \.self) { lens in
        Button(String(format: "%.2g", lens.displayFactor)) {
          Task { _ = await CaptureLab.shared.zoom(to: lens) }
        }
        .buttonStyle(.bordered)
      }
      Spacer()
      Text(lab.isRunning ? "running" : "stopped")
        .font(.caption)
        .foregroundStyle(lab.isRunning ? .green : .red)
    }
  }
}

// MARK: Details

struct InventoryView: View {
  @ObservedObject var runner = TestRunner.shared

  var body: some View {
    List {
      if let inventory = runner.latestInventory {
        Section("Teleprompter") {
          Text("Lists: \(inventory.teleprompterCameraIDs.count) cameras").font(.footnote)
          Text("Opens on (first launch): \(inventory.teleprompterDefaultCameraID ?? "-")").font(.footnote)
          ForEach(inventory.missingFromTeleprompter, id: \.self) { Text("Missing: \($0)").font(.footnote).foregroundStyle(.orange) }
        }
        ForEach(inventory.cameras) { camera in
          Section(camera.localizedName) {
            Text("\(camera.deviceType), \(camera.position)").font(.footnote)
            Text("In Teleprompter: \(camera.inTeleprompter ? "yes" : "no")").font(.footnote)
            if !camera.constituentDevices.isEmpty {
              Text("Lenses: " + camera.constituentDevices.joined(separator: "\n")).font(.caption2)
            }
            Text("Switch-over: \(camera.switchOverZoomFactors.map { String(format: "%g", $0) }.joined(separator: ", ")); display ×\(String(format: "%g", camera.displayZoomMultiplier))").font(.caption)
            Text("Teleprompter lens buttons (1080p30): \(camera.teleprompterLenses1080p30.joined(separator: ", "))").font(.caption)
            Text("Active: \(camera.activeFormat)").font(.caption2)
            Text("\(camera.formatCount) formats").font(.caption2)
          }
        }
      }
    }
    .navigationTitle("Cameras")
  }
}

struct EventLogView: View {
  @ObservedObject var eventLog = EventLog.shared

  var body: some View {
    List(eventLog.entries.reversed()) { entry in
      VStack(alignment: .leading, spacing: 2) {
        Text("\(entry.time.formatted(date: .omitted, time: .standard)) [\(entry.category)] \(entry.message)")
          .font(.caption.monospaced())
        if let data = entry.data, !data.isEmpty {
          Text(data.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
            .font(.caption2.monospaced())
            .foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle("Event log")
  }
}
