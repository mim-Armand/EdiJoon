import AVFoundation
import Darwin
import SwiftUI

#if os(macOS)
  import ScreenCaptureKit
#else
  import ReplayKit
#endif

/// The stop control stays available after the user returns to the editor.
/// A take always belongs to the project where recording began.
struct CaptureStopBadge: View {
  @ObservedObject var studio: Studio
  @ObservedObject private var take = ScreenTake.shared
  var body: some View {
    if take.owner === studio {
      if take.recording {
        Button {
          take.stop()
        } label: {
          Label(
            take.finishing ? String(localized: "Saving…") : String(localized: "Stop recording"),
            systemImage: "stop.circle.fill"
          )
          .foregroundStyle(.white).padding(12).background(.red, in: .capsule)
        }.buttonStyle(.plain).disabled(take.finishing).padding(8)
          .onChange(of: studio.projectID) { take.stop() }
          .onDisappear { take.stop() }
      } else if let message = take.message {
        HStack {
          Text(message).font(.callout)
          Button("Dismiss", systemImage: "xmark") { take.message = nil }.labelStyle(.iconOnly)
        }.padding().background(.regularMaterial, in: .rect(cornerRadius: 14)).padding()
      }
    }
  }
}

private enum CaptureFailure: LocalizedError {
  case access, microphone, combinedCamera, unavailable, interrupted, changed
  var errorDescription: String? {
    switch self {
    case .access: String(localized: "Allow access in Privacy & Security to use this input.")
    case .microphone:
      String(
        localized: "Allow microphone access for EdiJoon in Privacy & Security to record a take.")
    case .combinedCamera:
      String(
        localized:
          "This camera cannot preview video separately from its microphone. Choose a different camera."
      )
    case .changed:
      String(localized: "Project changed. Open Record to library to recover this take.")
    case .unavailable:
      String(localized: "This input is unavailable. Check the device and try again.")
    case .interrupted:
      String(localized: "Recording was interrupted. Check available storage and try again.")
    }
  }
}

/// A recording can carry an authorized microphone. Preview never needs one.
/// nil means no microphone, while an empty device ID selects the system default.
struct RecordingMicrophone: Sendable {
  let deviceID: String
  private init(_ deviceID: String) { self.deviceID = deviceID }

  #if os(macOS)
    @MainActor static func authorize(
      _ selection: String?,
      status: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
      request: @MainActor () async -> Bool = {
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        MacPreviewOutput.shared.refresh()
        return allowed
      }
    ) async throws -> Self? {
      try Task.checkCancellation()
      guard let selection else { return nil }
      switch status() {
      case .authorized: break
      case .notDetermined:
        let allowed = await request()
        try Task.checkCancellation()
        guard allowed else { throw CaptureFailure.microphone }
      default: throw CaptureFailure.microphone
      }
      return Self(selection)
    }

    /// Device names are only useful after opt-in and an existing grant. This
    /// path must never prompt or construct a live capture input.
    static func choices(
      enabled: Bool,
      status: () -> AVAuthorizationStatus = { AVCaptureDevice.authorizationStatus(for: .audio) },
      discover: () -> [String: String]
    ) -> [String: String] {
      guard enabled, status() == .authorized else { return [:] }
      return discover()
    }
  #endif
}

/// Only the UUID of a completed take is stored. Do not search the rest of the
/// media collection for candidates, or trust paths supplied by a saved file.
struct PendingTakeManifest {
  let root: URL
  private var media: URL { root.appendingPathComponent("Media", isDirectory: true) }
  private var manifest: URL { root.appendingPathComponent("PendingTakes.json") }

  private func directory(_ folder: URL) -> UUID? {
    guard let id = UUID(uuidString: folder.lastPathComponent),
      folder.path == media.appendingPathComponent(id.uuidString).path
    else { return nil }
    for directory in [root, media, folder] {
      guard
        let props = try? directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
        props.isDirectory == true, props.isSymbolicLink == false
      else { return nil }
    }
    return id
  }

  private func isCapture(_ url: URL) -> Bool {
    (url.pathExtension == "mov" && url.lastPathComponent.hasPrefix("Camera "))
      || (url.pathExtension == "mp4" && url.lastPathComponent.hasPrefix("Screen "))
  }

  private func isFile(_ url: URL, allowEmpty: Bool = false) -> Bool {
    guard
      let props = try? url.resourceValues(forKeys: [
        .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      ]),
      props.isRegularFile == true, props.isSymbolicLink == false
    else { return false }
    return allowEmpty || (props.fileSize ?? 0) > 0
  }

  func read() -> [URL] {
    guard isFile(manifest), let data = try? Data(contentsOf: manifest),
      let ids = try? JSONDecoder().decode([UUID].self, from: data)
    else { return [] }
    var seen = Set<UUID>()
    return ids.compactMap { id in
      let folder = media.appendingPathComponent(id.uuidString, isDirectory: true)
      guard seen.insert(id).inserted, directory(folder) == id,
        let children = try? FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: nil),
        children.count == 1, let url = children.first, isCapture(url), isFile(url)
      else { return nil }
      return url
    }
  }

  func save(_ files: [URL]) throws {
    let ids: [UUID] = files.compactMap { url in
      guard isCapture(url), isFile(url) else { return nil }
      return directory(url.deletingLastPathComponent())
    }
    let data = try JSONEncoder().encode(ids)
    #if os(iOS)
      try data.write(to: manifest, options: [.atomic, .completeFileProtectionUnlessOpen])
    #else
      try data.write(to: manifest, options: .atomic)
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
    #endif
  }

  /// The capture framework reported failure. Remove just its own destination,
  /// then remove the UUID directory only if empty. Never recursively delete.
  func discardFailed(_ url: URL) {
    let folder = url.deletingLastPathComponent()
    guard directory(folder) != nil, isCapture(url) else { return }
    if isFile(url, allowEmpty: true) { _ = unlink(url.path) }
    _ = rmdir(folder.path)
  }
}

/// A window may be closed or a project replaced while a take is finalizing.
/// Never add it to a different document without an explicit choice.
@MainActor private final class PendingTakes: ObservableObject {
  static let shared = PendingTakes()
  private let manifest: PendingTakeManifest
  @Published private(set) var files: [URL]
  private var importing = Set<URL>()

  private init() {
    let manifest = PendingTakeManifest(root: CreatorFiles.root)
    self.manifest = manifest
    files = manifest.read()
  }

  func discardFailed(_ url: URL) {
    guard !files.contains(url), !importing.contains(url) else { return }
    manifest.discardFailed(url)
  }

  func add(_ url: URL, studio: Studio?, project: UUID?) async throws {
    guard importing.insert(url).inserted else { throw CaptureFailure.unavailable }
    defer { importing.remove(url) }
    // The recorder has finalized its container. Journal it before the first
    // suspension, including when the original document has already closed.
    if !files.contains(url) { files.append(url) }
    try manifest.save(files)
    let media = try await MediaSource.open(url)
    guard let studio, studio.projectID == project else { throw CaptureFailure.changed }
    try studio.addMedia([media], toLibraryOnly: true)
    files.removeAll { $0 == url }
    try manifest.save(files)
  }
}

private enum MediaInputs {
  static func permission(_ type: AVMediaType) async throws {
    guard await AVCaptureDevice.requestAccess(for: type) else { throw CaptureFailure.access }
  }
  static var cameras: [AVCaptureDevice] {
    #if os(macOS)
      let types: [AVCaptureDevice.DeviceType] = [
        .builtInWideAngleCamera, .external, .continuityCamera,
      ]
    #else
      let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external]
    #endif
    return AVCaptureDevice.DiscoverySession(
      deviceTypes: types, mediaType: .video, position: .unspecified
    ).devices
  }
  #if os(macOS)
    static func microphoneNames() -> [String: String] {
      let devices = AVCaptureDevice.DiscoverySession(
        deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
      ).devices
      var names: [String: String] = [:]
      for device in devices { names[device.uniqueID] = device.localizedName }
      return names
    }
  #endif
  #if os(iOS)
    static func setMic(_ id: String?) throws {
      guard let id else { return }
      let audio = AVAudioSession.sharedInstance()
      try audio.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
      try audio.setActive(true)
      if !id.isEmpty {
        guard let choice = audio.availableInputs?.first(where: { $0.uid == id }) else {
          throw CaptureFailure.unavailable
        }
        try audio.setPreferredInput(choice)
      }
    }
    static func releaseMic() {
      let audio = AVAudioSession.sharedInstance()
      if audio.category == .playAndRecord, audio.mode == .videoRecording {
        try? audio.setPreferredInput(nil)
        try? audio.setActive(false, options: .notifyOthersOnDeactivation)
        try? audio.setCategory(.playback, mode: .moviePlayback)
      }
    }
  #endif
}

@MainActor private final class ScreenTake: NSObject, ObservableObject {
  static let shared = ScreenTake()
  @Published private(set) var recording = false
  @Published private(set) var finishing = false
  @Published var message: String?
  private(set) weak var owner: Studio?
  private var project: UUID?
  private var url: URL?
  #if os(macOS)
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private(set) var includesMicrophone = false
  #endif

  func begin(studio: Studio, microphone: String?, display: UInt32) async throws {
    guard url == nil else { throw CaptureFailure.unavailable }
    let destination = try CreatorFiles.newFile(
      ext: "mp4", stem: "Screen \(Date.now.formatted(date:.abbreviated,time:.shortened))")
    project = studio.projectID
    owner = studio
    message = nil
    url = destination
    do {
      #if os(macOS)
        let input = try await RecordingMicrophone.authorize(microphone)
        try Task.checkCancellation()
        guard studio.projectID == project else { throw CancellationError() }
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard studio.projectID == project else { throw CancellationError() }
        guard let target = content.displays.first(where: { $0.displayID == display }) else {
          throw CaptureFailure.unavailable
        }
        let filter = SCContentFilter(display: target, excludingWindows: [])
        let config = SCStreamConfiguration()
        let scale = min(
          Double(filter.pointPixelScale), 3840 / Double(max(1, max(target.width, target.height))))
        config.width = max(2, Int(Double(target.width) * scale / 2) * 2)
        config.height = max(2, Int(Double(target.height) * scale / 2) * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.capturesAudio = false
        config.captureMicrophone = input != nil
        if let input, !input.deviceID.isEmpty { config.microphoneCaptureDeviceID = input.deviceID }
        let source = SCStream(filter: filter, configuration: config, delegate: self)
        let settings = SCRecordingOutputConfiguration()
        guard settings.availableOutputFileTypes.contains(.mp4) else {
          throw CaptureFailure.unavailable
        }
        settings.outputFileType = .mp4
        settings.outputURL = destination
        let output = SCRecordingOutput(configuration: settings, delegate: self)
        try source.addRecordingOutput(output)
        self.output = output
        self.stream = source
        includesMicrophone = input != nil
        try Task.checkCancellation()
        try await source.startCapture()
      #else
        if microphone != nil { try await MediaInputs.permission(.audio) }
        try Task.checkCancellation()
        let recorder = RPScreenRecorder.shared()
        guard recorder.isAvailable, !recorder.isRecording else { throw CaptureFailure.unavailable }
        try MediaInputs.setMic(microphone)
        recorder.isMicrophoneEnabled = microphone != nil
        recorder.delegate = self
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
          recorder.startRecording { error in
            if let error { done.resume(throwing: error) } else { done.resume() }
          }
        }
      #endif
      if url == destination {
        recording = true
        if Task.isCancelled || studio.projectID != project { stop() }
      }
    } catch {
      PendingTakes.shared.discardFailed(destination)
      reset()
      throw error
    }
  }

  func stop() {
    guard recording, !finishing, let url else { return }
    finishing = true
    Task {
      do {
        #if os(macOS)
          guard let stream else { throw CaptureFailure.interrupted }
          try await stream.stopCapture()
        // SCRecordingOutput notifies us only after the container is finalized.
        #else
          try await RPScreenRecorder.shared().stopRecording(withOutput: url)
          await finished(url)
        #endif
      } catch {
        if self.url == url { fail(error) }
      }
    }
  }

  private func finished(_ file: URL) async {
    guard file == url else { return }
    finishing = true
    do {
      try await PendingTakes.shared.add(file, studio: owner, project: project)
      message = String(localized: "Screen recording saved in Media library.")
      reset()
    } catch {
      // This is a completed take. An import or manifest error must never
      // trigger cleanup of the recording, even if its journal write failed.
      message = error.localizedDescription
      reset()
    }
  }
  private func fail(_ error: Error) {
    if let url { PendingTakes.shared.discardFailed(url) }
    message = error.localizedDescription
    reset()
  }
  private func reset() {
    recording = false
    finishing = false
    url = nil
    #if os(macOS)
      stream = nil
      output = nil
      includesMicrophone = false
    #else
      if RPScreenRecorder.shared().delegate === self {
        RPScreenRecorder.shared().delegate = nil
        RPScreenRecorder.shared().isMicrophoneEnabled = false
      }
      MediaInputs.releaseMic()
    #endif
  }
}

#if os(macOS)
  extension ScreenTake: SCStreamDelegate, SCRecordingOutputDelegate {
    nonisolated func recordingOutputDidFinishRecording(_ output: SCRecordingOutput) {
      Task { @MainActor in
        guard self.output === output, let file = url else { return }
        await finished(file)
      }
    }
    nonisolated func recordingOutput(_ output: SCRecordingOutput, didFailWithError error: Error) {
      Task { @MainActor in
        guard self.output === output else { return }
        let active = stream
        fail(error)
        try? await active?.stopCapture()
      }
    }
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
      Task { @MainActor in if self.stream === stream { fail(error) } }
    }
  }
#else
  extension ScreenTake: RPScreenRecorderDelegate {
    nonisolated func screenRecorder(
      _ screenRecorder: RPScreenRecorder,
      didStopRecordingWith previewViewController: RPPreviewViewController?, error: Error?
    ) {
      Task { @MainActor in
        if self.recording && !self.finishing { fail(error ?? CaptureFailure.interrupted) }
      }
    }
  }
#endif

/// AVCaptureSession start and shutdown can block. Serialize all session
/// mutations on a dedicated queue and leave view updates on the main actor.
private final class CameraFeed: NSObject, AVCaptureFileOutputRecordingDelegate, @unchecked Sendable
{
  private let queue = DispatchQueue(label: "EdiJoon.camera", qos: .userInitiated)
  let session = AVCaptureSession()
  private let output = AVCaptureMovieFileOutput()
  private var coordinator: AVCaptureDevice.RotationCoordinator?
  private var completion: (@MainActor (Result<URL, Error>) -> Void)?

  #if os(macOS)
    // Only mutate these properties on the camera queue. Keep the video input
    // and preview layer running across takes, even if microphone setup fails.
    private var audioInput: AVCaptureDeviceInput?
    private var stopRequested = false
    private var closeAfterTake = false

    private func attach(_ microphone: RecordingMicrophone) throws {
      let id = microphone.deviceID
      let device = id.isEmpty ? AVCaptureDevice.default(for: .audio) : AVCaptureDevice(uniqueID: id)
      guard let device, device.hasMediaType(.audio) else { throw CaptureFailure.unavailable }
      let input = try AVCaptureDeviceInput(device: device)
      guard session.canAddInput(input) else { throw CaptureFailure.unavailable }
      session.beginConfiguration()
      session.addInput(input)
      audioInput = input
      session.commitConfiguration()
      guard output.connection(with: .audio)?.isEnabled == true else {
        throw CaptureFailure.unavailable
      }
    }

    private func detachMicrophone() {
      guard let audioInput else { return }
      session.beginConfiguration()
      session.removeInput(audioInput)
      self.audioInput = nil
      session.commitConfiguration()
    }
  #endif

  func prepare(camera: String, mic: String? = nil) async throws {
    try await MediaInputs.permission(.video)
    #if os(iOS)
      if mic != nil { try await MediaInputs.permission(.audio) }
    #endif
    try Task.checkCancellation()
    try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
      queue.async { [self] in
        do {
          guard let camera = AVCaptureDevice(uniqueID: camera) else {
            throw CaptureFailure.unavailable
          }
          #if os(macOS)
            // A combined input must not open an audio port in video preview.
            guard !camera.hasMediaType(.audio) else { throw CaptureFailure.combinedCamera }
            let inputs = [try AVCaptureDeviceInput(device: camera)]
          #else
            var inputs = [try AVCaptureDeviceInput(device: camera)]
            if let mic {
              try MediaInputs.setMic(mic)
              let device = AVCaptureDevice.default(for: .audio)
              guard let device else { throw CaptureFailure.unavailable }
              inputs.append(try AVCaptureDeviceInput(device: device))
            }
          #endif
          session.beginConfiguration()
          #if os(iOS)
            session.automaticallyConfiguresApplicationAudioSession = false
          #endif
          if session.canSetSessionPreset(.high) { session.sessionPreset = .high }
          for input in session.inputs { session.removeInput(input) }
          for current in session.outputs { session.removeOutput(current) }
          for input in inputs {
            guard session.canAddInput(input) else {
              session.commitConfiguration()
              throw CaptureFailure.unavailable
            }
            session.addInput(input)
          }
          guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw CaptureFailure.unavailable
          }
          session.addOutput(output)
          session.commitConfiguration()
          coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
          session.startRunning()
          guard session.isRunning else { throw CaptureFailure.unavailable }
          done.resume()
        } catch { done.resume(throwing: error) }
      }
    }
  }

  func start(
    to url: URL, microphone: RecordingMicrophone? = nil,
    completion: @escaping @MainActor (Result<URL, Error>) -> Void
  ) {
    queue.async { [self] in
      guard session.isRunning, !output.isRecording else {
        Task { @MainActor in completion(.failure(CaptureFailure.unavailable)) }
        return
      }
      #if os(macOS)
        guard self.completion == nil else {
          Task { @MainActor in completion(.failure(CaptureFailure.unavailable)) }
          return
        }
        do {
          if let microphone { try attach(microphone) }
          guard session.isRunning else { throw CaptureFailure.unavailable }
        } catch {
          detachMicrophone()
          Task { @MainActor in completion(.failure(error)) }
          return
        }
        stopRequested = false
      #endif
      self.completion = completion
      if let angle = coordinator?.videoRotationAngleForHorizonLevelCapture,
        let link = output.connection(with: .video),
        link.isVideoRotationAngleSupported(angle)
      {
        link.videoRotationAngle = angle
      }
      output.startRecording(to: url, recordingDelegate: self)
    }
  }

  func stop(close: Bool = false) {
    queue.async { [self] in
      #if os(macOS)
        stopRequested = true
      #endif
      if output.isRecording { output.stopRecording() }
      if close {
        #if os(macOS)
          // The file output still owns its connections until didFinish.
          if completion != nil {
            closeAfterTake = true
            return
          }
        #endif
        session.stopRunning()
        #if os(iOS)
          MediaInputs.releaseMic()
        #else
          detachMicrophone()
        #endif
      }
    }
  }

  #if os(macOS)
    // Stop may arrive before AVCaptureMovieFileOutput reports isRecording.
    func fileOutput(
      _ output: AVCaptureFileOutput, didStartRecordingTo fileURL: URL,
      from connections: [AVCaptureConnection]
    ) {
      queue.async { [self] in
        if stopRequested && self.output.isRecording { self.output.stopRecording() }
      }
    }
  #endif

  func fileOutput(
    _ output: AVCaptureFileOutput, didFinishRecordingTo url: URL,
    from connections: [AVCaptureConnection], error: Error?
  ) {
    queue.async { [self] in
      #if os(macOS)
        detachMicrophone()
        if closeAfterTake { session.stopRunning() }
      #endif
      let done = completion
      completion = nil
      let saved = (error as NSError?)?.userInfo[AVErrorRecordingSuccessfullyFinishedKey] as? Bool
      Task { @MainActor in
        if let error, saved != true { done?(.failure(error)) } else { done?(.success(url)) }
      }
    }
  }
}

#if os(macOS)
  private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      let layer = AVCaptureVideoPreviewLayer(session: session)
      layer.videoGravity = .resizeAspect
      view.layer = layer
      view.wantsLayer = true
      return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
  }
#else
  private final class CameraView: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
  }
  private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    func makeUIView(context: Context) -> CameraView {
      let view = CameraView()
      let layer = view.layer as? AVCaptureVideoPreviewLayer
      layer?.session = session
      layer?.videoGravity = .resizeAspect
      return view
    }
    func updateUIView(_ view: CameraView, context: Context) {}
  }
#endif

struct MediaCapturePanel: View {
  @ObservedObject var studio: Studio
  @ObservedObject private var screen = ScreenTake.shared
  @ObservedObject private var inbox = PendingTakes.shared
  @State private var camera = ""
  @State private var mic = ""
  @State private var microphones: [String: String] = [:]
  @State private var cameras: [String: String] = [:]
  @State private var feed: CameraFeed?
  @State private var preparing: Task<Void, Never>?
  @State private var recording = false
  @State private var saving = false
  @State private var message = ""
  @State private var display: UInt32 = 0
  @State private var displays: [UInt32: String] = [:]
  @State private var microphoneEnabled = false
  @State private var mode = 0
  @State private var preview: CGImage?

  var body: some View {
    Form {
      Section {
        Picker("Capture", selection: $mode) {
          Text("Camera").tag(0)
          Text("Screen").tag(1)
        }.pickerStyle(.segmented).disabled(feed != nil)
        if mode == 0 {
          Picker("Camera", selection: $camera) {
            if cameras.isEmpty { Text("No camera").tag("") }
            ForEach(cameras.keys.sorted(), id: \.self) { Text(cameras[$0] ?? "").tag($0) }
          }.disabled(feed != nil)
        }
        #if os(macOS)
          if mode == 1 && screen.recording {
            LabeledContent("Microphone") { Text(screen.includesMicrophone ? "On" : "Off") }
          } else {
            microphoneOptions
            if mode == 1 {
              Picker("Display", selection: $display) {
                ForEach(displays.keys.sorted(), id: \.self) { Text(displays[$0] ?? "").tag($0) }
              }
            }
          }
        #else
          microphoneOptions.disabled(feed != nil)
        #endif
      }.disabled(preparing != nil || recording || saving || screen.recording)
      if studio.clips.first?.media == nil && !studio.clips.isEmpty {
        Text("Saving your first take replaces the sample reel. Undo returns to the sample.")
          .foregroundStyle(.secondary)
      }
      if mode == 0 { cameraControls } else { screenControls }
      if !message.isEmpty { Text(message) }
      if let text = screen.message { Text(text) }
      if !inbox.files.isEmpty {
        Section("Takes waiting to be added") {
          ForEach(inbox.files, id: \.self) { file in
            Button {
              let id = studio.projectID
              Task {
                do {
                  try await inbox.add(file, studio: studio, project: id)
                  screen.message = nil
                  message = String(localized: "Recording added to Media library.")
                } catch { message = error.localizedDescription }
              }
            } label: {
              Label("Add \(file.lastPathComponent)", systemImage: "plus.circle")
            }
          }
        }
      }
    }.formStyle(.grouped).navigationTitle("Record to library")
      .interactiveDismissDisabled(recording || saving)
      .onAppear {
        cameras.removeAll()
        for c in MediaInputs.cameras {
          #if os(macOS)
            if c.hasMediaType(.audio) { continue }
          #endif
          cameras[c.uniqueID] = c.localizedName
        }
        let current = AVCaptureDevice.default(for: .video)?.uniqueID
        camera =
          current.flatMap { cameras[$0] == nil ? nil : $0 } ?? cameras.keys.sorted().first ?? ""
        #if os(macOS)
          updateMicrophoneOptions()
          for device in NSScreen.screens {
            if let id = device.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
              as? UInt32
            {
              displays[id] = device.localizedName
            }
          }
          display = displays.keys.sorted().first ?? 0
        #endif
        if screen.recording { mode = 1 }
      }
      .onChange(of: microphoneEnabled) {
        #if os(macOS)
          updateMicrophoneOptions()
        #else
          if microphoneEnabled {
            do {
              let audio = AVAudioSession.sharedInstance()
              try audio.setCategory(
                .playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
              microphones.removeAll()
              for device in audio.availableInputs ?? [] {
                microphones[device.uid] = device.portName
              }
              if microphones[mic] == nil { mic = "" }
            } catch { message = error.localizedDescription }
          } else {
            MediaInputs.releaseMic()
          }
        #endif
      }
      .onDisappear {
        preparing?.cancel()
        feed?.stop(close: true)
        feed = nil
        #if os(iOS)
          if !screen.recording { MediaInputs.releaseMic() }
        #endif
      }
  }

  @ViewBuilder private var microphoneOptions: some View {
    Toggle("Include microphone", isOn: $microphoneEnabled)
      .accessibilityIdentifier("includeMicrophone")
    if microphoneEnabled {
      Picker("Microphone", selection: $mic) {
        Text("System default").tag("")
        ForEach(microphones.keys.sorted(), id: \.self) { Text(microphones[$0] ?? "").tag($0) }
      }
      #if os(macOS)
        if microphones.isEmpty && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        {
          Text(
            "The first take uses the system microphone. You can choose another after allowing access when you record."
          )
          .font(.caption).foregroundStyle(.secondary)
        }
      #endif
    }
  }

  #if os(macOS)
    private func updateMicrophoneOptions() {
      microphones = RecordingMicrophone.choices(
        enabled: microphoneEnabled, discover: MediaInputs.microphoneNames)
      guard microphoneEnabled else { return }
      if microphones[mic] == nil { mic = "" }
    }
  #endif

  @ViewBuilder private var cameraControls: some View {
    Section {
      if let feed {
        CameraPreview(session: feed.session).frame(height: 215).background(.black)
          .accessibilityLabel("Camera preview")
        if recording {
          Button("Stop and save", systemImage: "stop.circle.fill") {
            saving = true
            feed.stop()
          }.disabled(saving)
        } else {
          Button("Record camera", systemImage: "record.circle") { record() }
            .disabled(preparing != nil)
          Button("Change inputs") {
            feed.stop(close: true)
            self.feed = nil
          }.disabled(preparing != nil)
        }
      } else {
        Button("Preview input", systemImage: "video") {
          message = ""
          preparing = Task {
            defer { preparing = nil }
            let next = await Task.detached(priority: .userInitiated) { CameraFeed() }.value
            guard !Task.isCancelled else { return }
            do {
              #if os(macOS)
                try await next.prepare(camera: camera)
              #else
                try await next.prepare(camera: camera, mic: microphoneEnabled ? mic : nil)
              #endif
              guard !Task.isCancelled else {
                next.stop(close: true)
                return
              }
              feed = next
            } catch {
              message = error.localizedDescription
              next.stop(close: true)
            }
          }
        }.disabled(camera.isEmpty || preparing != nil)
      }
    } footer: {
      Text("Preview before recording. Leaving this panel finishes the current camera take.")
    }
  }

  @ViewBuilder private var screenControls: some View {
    Section {
      #if os(macOS)
        if let preview {
          Image(decorative: preview, scale: 1).resizable().scaledToFit().frame(maxHeight: 200)
        }
        Button("Preview display", systemImage: "display") {
          preparing = Task {
            defer { preparing = nil }
            do {
              let content = try await SCShareableContent.excludingDesktopWindows(
                false, onScreenWindowsOnly: true)
              guard let target = content.displays.first(where: { $0.displayID == display }) else {
                throw CaptureFailure.unavailable
              }
              let config = SCStreamConfiguration()
              config.capturesAudio = false
              config.captureMicrophone = false
              config.width = 720
              config.height = 720 * target.height / max(1, target.width)
              preview = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(display: target, excludingWindows: []),
                configuration: config)
            } catch { message = error.localizedDescription }
          }
        }.disabled(screen.recording || preparing != nil).onChange(of: display) { preview = nil }
        Text(
          "Everything on this display will be recorded, including notifications. System audio is excluded."
        )
      #else
        Text("Records this app and its sound. Protected content and other apps are excluded.")
      #endif
      if screen.recording {
        Button("Stop and save", systemImage: "stop.circle.fill") { screen.stop() }.disabled(
          screen.finishing)
      } else {
        Button("Record screen", systemImage: "record.circle") {
          preparing = Task {
            defer { preparing = nil }
            message = ""
            do {
              try await screen.begin(
                studio: studio, microphone: microphoneEnabled ? mic : nil, display: display)
              #if os(macOS)
                if !Task.isCancelled { updateMicrophoneOptions() }
              #endif
            } catch { message = error.localizedDescription }
          }
        }.disabled(preparing != nil)
      }
    } footer: {
      Text(
        "Return to the editor while recording. Use the red stop button to add the take to Media library."
      )
    }
  }

  private func record() {
    guard let feed else { return }
    #if os(macOS)
      guard preparing == nil, !recording, !saving else { return }
      let project = studio.projectID
      let selection = microphoneEnabled ? mic : nil
      message = ""
      preparing = Task {
        defer { preparing = nil }
        do {
          let microphone = try await RecordingMicrophone.authorize(selection)
          try Task.checkCancellation()
          guard self.feed === feed, project == studio.projectID else { return }
          startRecording(feed, microphone: microphone)
          if microphone != nil { updateMicrophoneOptions() }
        } catch is CancellationError {
        } catch {
          message = error.localizedDescription
        }
      }
    #else
      startRecording(feed)
    #endif
  }

  private func startRecording(_ feed: CameraFeed, microphone: RecordingMicrophone? = nil) {
    do {
      let file = try CreatorFiles.newFile(
        ext: "mov", stem: "Camera \(Date.now.formatted(date:.abbreviated,time:.shortened))")
      let project = studio.projectID
      recording = true
      message = ""
      feed.start(to: file, microphone: microphone) { result in
        Task { @MainActor in
          defer {
            recording = false
            saving = false
          }
          do {
            if case .failure = result { inbox.discardFailed(file) }
            try await inbox.add(result.get(), studio: studio, project: project)
            message = String(localized: "Camera recording saved in Media library.")
          } catch { message = error.localizedDescription }
        }
      }
    } catch {
      message = error.localizedDescription
      recording = false
    }
  }
}
