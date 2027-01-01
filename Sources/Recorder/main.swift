import AVFoundation
import AppKit
import ScreenCaptureKit

// An embedded XPC service inherits the playback app's TCC restrictions.
// This accessory runs only for one authenticated editor connection.
@MainActor private final class Session: NSObject, NSApplicationDelegate {
  private var channel: RecorderChannel?
  private var media: URL!
  private var camera: RecordingCamera?
  private var screen: RecordingScreen?
  private var voice: RecordingVoice?
  private var closed = false
  private var destination: URL?
  private var activity: NSObjectProtocol?
  private var previewWatch: Task<Void, Never>?
  private var preview = MacRecording.PreviewProgress()
  private var acknowledge: (() -> Void)?

  func applicationDidFinishLaunching(_ notification: Notification) {
    let args = CommandLine.arguments
    guard args.count == 3, let id = UUID(uuidString: args[1]), let pid = pid_t(args[2]),
      let editor = NSRunningApplication(processIdentifier: pid)?.bundleURL,
      editor.deletingLastPathComponent().resolvingSymlinksInPath().path
        == Bundle.main.bundleURL.deletingLastPathComponent().resolvingSymlinksInPath().path,
      let identifier = Bundle(url: editor)?.bundleIdentifier
    else {
      NSApp.terminate(nil)
      return
    }
    media = URL.applicationSupportDirectory.appendingPathComponent(identifier, isDirectory: true)
      .appendingPathComponent("Creator/Media", isDirectory: true)
    Task {
      do {
        let fd = try await Task.detached(priority: .userInitiated) {
          try RecorderSocket.connect(id: id, to: editor, pid: pid)
        }.value
        let link = RecorderChannel(fd: fd)
        channel = link
        self.start(link)
      } catch { NSApp.terminate(nil) }
    }
  }

  private func start(_ link: RecorderChannel) {
    link.start(
      receive: { [weak self] in self?.receive($0) },
      disconnected: { [weak self] in self?.disconnect() })
  }

  private func receive(_ command: RecorderMessage) {
    guard !closed else { return }
    switch command {
    case .inputs:
      let status = AVCaptureDevice.authorizationStatus(for: .audio)
      var names: [String: String] = [:]
      if status == .authorized {
        let devices = AVCaptureDevice.DiscoverySession(
          deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
        for device in devices.devices where !device.hasMediaType(.video) {
          names[device.uniqueID] = device.localizedName
        }
      }
      channel?.send(.devices(status.rawValue, names))
    case .access:
      Task {
        let allowed: Bool
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: allowed = await AVCaptureDevice.requestAccess(for: .audio)
        case .authorized: allowed = true
        default: allowed = false
        }
        channel?.send(.allowed(allowed))
      }
    case .prepare(let id): Task { await prepare(id) }
    case .screenPreview(let display):
      Task { channel?.send(.image(try? await displayPreview(display))) }
    case .ack:
      guard let ack = acknowledge else { return }
      preview.acknowledged()
      ack()
      acknowledge = nil
    case .camera(let path, let mic):
      do {
        guard let camera else { throw CocoaError(.featureUnsupported) }
        let file = try begin(path, ext: "mov")
        camera.start(
          to: file, microphone: mic,
          started: { [weak self] in
            Task { @MainActor in self?.channel?.send(.started(nil)) }
          },
          completion: { [weak self] result in
            Task { @MainActor in self?.finish(file, result: result) }
          })
      } catch { channel?.send(.started(error.localizedDescription)) }
    case .screen(let path, let display, let mic):
      Task { await recordScreen(path, display: display, microphone: mic) }
    case .voice(let path, let monitor, let limit):
      do {
        let file = try begin(path, ext: "caf")
        let capture = RecordingVoice()
        voice = capture
        do {
          try capture.start(
            to: file, monitor: monitor, limit: limit,
            level: { [weak self] elapsed, peak in self?.channel?.send(.meter(elapsed, peak)) },
            completion: { [weak self] result in self?.finish(file, result: result) })
          channel?.send(.started(nil))
        } catch {
          clearTake()
          throw error
        }
      } catch { channel?.send(.started(error.localizedDescription)) }
    case .stop(let close):
      closed = close
      stop()
    default: disconnect()
    }
  }

  private func displayPreview(_ display: UInt32) async throws -> Data? {
    let content = try await SCShareableContent.excludingDesktopWindows(
      false, onScreenWindowsOnly: true)
    guard !closed, let target = content.displays.first(where: { $0.displayID == display }) else {
      return nil
    }
    let config = SCStreamConfiguration()
    config.capturesAudio = false
    config.captureMicrophone = false
    config.width = 720
    config.height = max(1, min(2160, 720 * target.height / max(1, target.width)))
    let image = try await SCScreenshotManager.captureImage(
      contentFilter: SCContentFilter(display: target, excludingWindows: []), configuration: config)
    return NSBitmapImageRep(cgImage: image).representation(
      using: .jpeg, properties: [.compressionFactor: 0.85])
  }

  private func prepare(_ id: String) async {
    do {
      guard !closed, camera == nil, destination == nil else { throw CancellationError() }
      let capture = RecordingCamera { [weak self] frame, ack in
        guard let (width, height, data) = RecorderFrame.pack(frame) else {
          ack()
          return
        }
        Task { @MainActor in
          guard let self, !self.closed else {
            ack()
            return
          }
          self.preview.sent()
          self.acknowledge = ack
          self.channel?.send(.frame(width, height, data))
        }
      }
      camera = capture
      activity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiated, reason: "Camera preview")
      try await capture.prepare(camera: id)
      guard !closed else { throw CancellationError() }
      // Do not offer Record until a real frame has passed the converter.
      let deadline = ContinuousClock.now + .seconds(6)
      while !preview.receivedFrame {
        guard !closed, .now < deadline else { throw CocoaError(.featureUnsupported) }
        try await Task.sleep(for: .milliseconds(40))
      }
      channel?.send(.prepared(nil))
      previewWatch = Task { [weak self] in
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
          guard let self, !self.closed else { return }
          if self.preview.isStalled() {
            self.channel?.send(.previewLost)
            return
          }
        }
      }
    } catch {
      camera?.stop(close: true)
      camera = nil
      closed = true
      clearTake()
      channel?.send(
        .prepared(
          (error as? CocoaError)?.code == .fileReadNoPermission
            ? "cameraAccess" : error.localizedDescription))
    }
  }

  private func begin(_ path: String, ext: String) throws -> URL {
    guard !closed, destination == nil else { throw CocoaError(.fileWriteNoPermission) }
    let file = try MacRecording.validateDestination(path, media: media, ext: ext)
    if activity == nil {
      activity = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Recording")
    }
    destination = file
    return file
  }

  private func recordScreen(_ path: String, display: UInt32, microphone: String?) async {
    do {
      let file = try begin(path, ext: "mp4")
      let capture = RecordingScreen()
      screen = capture
      // A file callback may precede the stream start callback.
      var ready = false
      var early: Result<URL, Error>?
      do {
        try await capture.start(to: file, display: display, microphone: microphone) {
          [weak self] result in
          if ready { self?.finish(file, result: result) } else { early = result }
        }
        ready = true
        channel?.send(.started(nil))
        if let early { finish(file, result: early) }
      } catch {
        clearTake()
        throw error
      }
    } catch {
      let denied = (error as? SCStreamError)?.code == .userDeclined
      channel?.send(.started(denied ? "screenAccess" : error.localizedDescription))
    }
  }

  private func finish(_ file: URL, result: Result<URL, Error>) {
    guard file == destination else { return }
    switch result {
    case .success: channel?.send(.finished(file.path, nil))
    case .failure(let error): channel?.send(.finished(file.path, error.localizedDescription))
    }
    clearTake()
  }

  private func clearTake() {
    destination = nil
    screen = nil
    voice = nil
    if camera == nil || closed, let activity {
      ProcessInfo.processInfo.endActivity(activity)
      self.activity = nil
    }
    if channel == nil { NSApp.terminate(nil) }
  }

  private func stop() {
    if closed { previewWatch?.cancel() }
    camera?.stop(close: closed)
    screen?.stop()
    voice?.stop()
  }

  private func disconnect() {
    channel?.close()
    channel = nil
    closed = true
    stop()
    if destination == nil {
      NSApp.terminate(nil)
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 30) { NSApp.terminate(nil) }
    }
  }
}

MainActor.assumeIsolated {
  let app = NSApplication.shared
  let delegate = Session()
  app.delegate = delegate
  withExtendedLifetime(delegate) { app.run() }
}
