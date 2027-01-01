#if os(macOS)
  import AVFoundation
  @preconcurrency import ScreenCaptureKit
  import SwiftUI

  /// One editor session owns either a camera preview with successive takes,
  /// a display recording, or a voiceover. Inputs are created only on demand.
  @MainActor final class MacRecorder {
    private static let sessions = NSHashTable<MacRecorder>(options: [
      .weakMemory, .objectPointerPersonality,
    ])
    static var isCapturing: Bool { sessions.allObjects.contains { $0.take != nil } }

    private let media: URL
    private let makeCamera: @MainActor () -> any MacRecording.Camera
    private let makeScreen: @MainActor () -> any MacRecording.Screen
    private let makeVoice: @MainActor () -> any MacRecording.Voice
    private var camera: (any MacRecording.Camera)?
    private var screenCapture: (any MacRecording.Screen)?
    private var voiceCapture: (any MacRecording.Voice)?
    private var activity: NSObjectProtocol?
    private var previewWatch: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var preparing = false
    private var closed = false
    private var take: Take?
    var level: ((Double, Float) -> Void)?
    var previewLost: (() -> Void)?
    fileprivate var previewLayer: AVCaptureVideoPreviewLayer? { camera?.previewLayer }

    private final class Take {
      let file: URL
      let completion: MacRecording.Completion

      init(_ file: URL, completion: @escaping MacRecording.Completion) {
        self.file = file
        self.completion = completion
      }
    }

    private struct Failure: LocalizedError {
      let message: String
      var errorDescription: String? { message }
    }

    struct Interrupted: LocalizedError {
      var errorDescription: String? {
        String(localized: "Recording was interrupted. Check available storage and try again.")
      }
    }

    init(
      media: URL = CreatorFiles.root.appendingPathComponent("Media", isDirectory: true),
      makeCamera: @escaping @MainActor () -> any MacRecording.Camera = { RecordingCamera() },
      makeScreen: @escaping @MainActor () -> any MacRecording.Screen = { RecordingScreen() },
      makeVoice: @escaping @MainActor () -> any MacRecording.Voice = { RecordingVoice() }
    ) {
      self.media = media
      self.makeCamera = makeCamera
      self.makeScreen = makeScreen
      self.makeVoice = makeVoice
      Self.sessions.add(self)
    }

    deinit {
      previewWatch?.cancel()
      timeout?.cancel()
      if let activity { ProcessInfo.processInfo.endActivity(activity) }
      if !closed {
        Task { @MainActor [camera, screenCapture, voiceCapture] in
          camera?.stop(close: true)
          screenCapture?.stop()
          voiceCapture?.stop()
        }
      }
    }

    static func hasData(_ file: URL) -> Bool {
      guard
        let info = try? file.resourceValues(forKeys: [
          .fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey,
        ])
      else { return false }
      return info.isRegularFile == true && info.isSymbolicLink == false && (info.fileSize ?? 0) > 0
    }

    func inputs() async throws -> (status: AVAuthorizationStatus, devices: [String: String]) {
      try Task.checkCancellation()
      guard !closed else { throw Interrupted() }
      let status = AVCaptureDevice.authorizationStatus(for: .audio)
      guard status == .authorized else { return (status, [:]) }
      let names = await Task.detached(priority: .userInitiated) {
        let devices = AVCaptureDevice.DiscoverySession(
          deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        var names: [String: String] = [:]
        for device in devices.devices where !device.hasMediaType(.video) {
          names[device.uniqueID] = device.localizedName
        }
        return names
      }.value
      try Task.checkCancellation()
      guard !closed else { throw CancellationError() }
      return (status, names)
    }

    func requestMicrophone() async throws -> Bool {
      try Task.checkCancellation()
      guard !closed else { throw Interrupted() }
      switch AVCaptureDevice.authorizationStatus(for: .audio) {
      case .authorized: return true
      case .notDetermined:
        let allowed = await AVCaptureDevice.requestAccess(for: .audio)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return allowed
      default: return false
      }
    }

    func screenPreview(display: UInt32) async throws -> CGImage {
      try Task.checkCancellation()
      guard !closed else { throw Interrupted() }
      do {
        let content = try await SCShareableContent.excludingDesktopWindows(
          false, onScreenWindowsOnly: true)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        guard let target = content.displays.first(where: { $0.displayID == display }) else {
          throw RecordingScreen.DisplayUnavailable()
        }
        let config = SCStreamConfiguration()
        config.capturesAudio = false
        config.captureMicrophone = false
        config.width = 720
        config.height = max(1, min(2160, 720 * target.height / max(1, target.width)))
        let image = try await SCScreenshotManager.captureImage(
          contentFilter: SCContentFilter(display: target, excludingWindows: []), configuration: config)
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        return image
      } catch let error as SCStreamError where error.code == .userDeclined {
        throw Failure(
          message: String(
            localized:
                "Allow EdiJoon in Privacy & Security → Screen & System Audio Recording, then reopen EdiJoon to preview your display."
          ))
      }
    }

    func prepare(camera id: String) async throws {
      try Task.checkCancellation()
      guard !closed, camera == nil, take == nil else { throw Interrupted() }
      let capture = makeCamera()
      camera = capture
      preparing = true
      defer { preparing = false }
      beginActivity("Camera preview")
      do {
        try await capture.prepare(camera: id)
        // Require a real camera frame before offering Record.
        let deadline = ContinuousClock.now + .seconds(6)
        while !capture.progress.receivedFrame {
          guard !closed else { throw CancellationError() }
          guard .now < deadline else { throw Interrupted() }
          try await Task.sleep(for: .milliseconds(40))
        }
        try Task.checkCancellation()
        guard !closed else { throw CancellationError() }
        previewWatch = Task { [weak self] in
          while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            guard let self, !self.closed else { return }
            if capture.progress.isStalled() {
              self.previewLost?()
              self.stop(close: true)
              return
            }
          }
        }
      } catch {
        stop(close: true)
        if (error as? CocoaError)?.code == .fileReadNoPermission {
          throw Failure(
            message: String(
              localized: "Allow EdiJoon in Privacy & Security → Camera to use this input."))
        }
        throw error
      }
    }

    func start(
      to url: URL, microphone: RecordingMicrophone?,
      started: @escaping @MainActor () -> Void = {},
      completion: @escaping MacRecording.Completion
    ) {
      do {
        guard let camera else { throw Interrupted() }
        let take = try begin(url, ext: "mov", completion: completion)
        camera.start(
          to: take.file, microphone: microphone?.deviceID,
          started: { [weak self] in
            guard let self, self.take === take, self.timeout == nil else { return }
            started()
          },
          completion: { [weak self] in self?.finish(take, result: $0) })
      } catch { completion(.failure(error)) }
    }

    func screen(
      to url: URL, display: UInt32, microphone: RecordingMicrophone?,
      completion: @escaping MacRecording.Completion
    ) async throws {
      try await screen(
        to: url, display: display, authorizeMicrophone: { microphone }, completion: completion)
    }

    func screen(
      to url: URL, display: UInt32, authorizeMicrophone: MacRecording.AuthorizeMicrophone,
      completion: @escaping MacRecording.Completion
    ) async throws {
      try Task.checkCancellation()
      guard camera == nil else { throw Interrupted() }
      let take = try begin(url, ext: "mp4", completion: completion)
      let capture = makeScreen()
      screenCapture = capture
      do {
        try await withTaskCancellationHandler {
          try await capture.start(
            to: take.file, display: display, authorizeMicrophone: authorizeMicrophone
          ) {
            [weak self] in self?.finish(take, result: $0)
          }
        } onCancel: {
          Task { @MainActor [weak self] in
            guard let self, self.take === take else { return }
            self.stop(close: true)
          }
        }
      } catch {
        // Startup failures are thrown to the caller. Only an actual take
        // can deliver a file completion, even if it ended during startup.
        if self.take === take { clearTake() }
        if (error as? SCStreamError)?.code == .userDeclined {
          throw Failure(
            message: String(
              localized:
                "Allow EdiJoon in Privacy & Security → Screen & System Audio Recording, then reopen EdiJoon and try again."
            ))
        }
        throw error
      }
    }

    func voice(
      to url: URL, monitor: Bool, limit: Double,
      started: @escaping @MainActor () -> Void = {},
      completion: @escaping MacRecording.Completion
    ) {
      do {
        guard camera == nil else { throw Interrupted() }
        let take = try begin(url, ext: "caf", completion: completion)
        let capture = makeVoice()
        voiceCapture = capture
        do {
          try capture.start(
            to: take.file, monitor: monitor, limit: limit,
            level: { [weak self] elapsed, peak in
              guard let self, self.take === take else { return }
              self.level?(elapsed, peak)
            },
            completion: { [weak self] in self?.finish(take, result: $0) })
          if self.take === take { started() }
        } catch { finish(take, result: .failure(error)) }
      } catch { completion(.failure(error)) }
    }

    private func beginActivity(_ reason: String) {
      if activity == nil {
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: reason)
      }
    }

    private func begin(_ url: URL, ext: String, completion: @escaping MacRecording.Completion)
      throws -> Take
    {
      try Task.checkCancellation()
      guard !closed, !preparing, take == nil, url.isFileURL else { throw Interrupted() }
      let file = try MacRecording.validateDestination(url.path, media: media, ext: ext)
      let take = Take(file, completion: completion)
      self.take = take
      beginActivity("Recording")
      return take
    }

    private func finish(_ take: Take, result: Result<URL, Error>) {
      guard self.take === take else { return }
      clearTake()
      take.completion(result.map { _ in take.file })
    }

    private func clearTake() {
      timeout?.cancel()
      timeout = nil
      take = nil
      voiceCapture = nil
      screenCapture = nil
      if closed { camera = nil }
      if camera == nil, let activity {
        ProcessInfo.processInfo.endActivity(activity)
        self.activity = nil
      }
    }

    func stop(close: Bool = false) {
      guard !closed else { return }
      closed = close
      if closed { previewWatch?.cancel() }
      camera?.stop(close: close)
      screenCapture?.stop()
      voiceCapture?.stop()
      guard let take else {
        if closed { clearTake() }
        return
      }
      // ScreenCaptureKit handles its own finalization deadline. A missing
      // movie delegate callback must also release the camera and the editor.
      guard camera != nil, timeout == nil else { return }
      timeout = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(30)) } catch { return }
        guard let self, self.take === take else { return }
        if !self.closed { self.previewLost?() }
        self.closed = true
        self.previewWatch?.cancel()
        self.camera?.abort()
        self.finish(take, result: .failure(Interrupted()))
      }
    }
  }

  struct CameraPreview: NSViewRepresentable {
    let recorder: MacRecorder
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      view.layer = recorder.previewLayer
      view.wantsLayer = true
      return view
    }
    func updateNSView(_ view: NSView, context: Context) {
      if view.layer !== recorder.previewLayer { view.layer = recorder.previewLayer }
    }
  }
#endif
